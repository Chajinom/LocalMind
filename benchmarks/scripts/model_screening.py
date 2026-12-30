#!/usr/bin/env python3
import json
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time
import traceback
import shlex
from datetime import datetime
from pathlib import Path

BENCH_ROOT = Path(__file__).resolve().parents[1]
OUT = Path(os.environ.get("LOCALMIND_SCREENING_OUT", BENCH_ROOT / "results" / "screening"))
OUT.mkdir(parents=True, exist_ok=True)

CONFIG_PATH = Path(os.environ.get("LOCALMIND_MODELS_CONFIG", BENCH_ROOT / "models.local.json"))
if not CONFIG_PATH.exists():
    raise SystemExit(
        f"Missing model config: {CONFIG_PATH}\n"
        "Copy benchmarks/models.example.json to benchmarks/models.local.json "
        "and edit the absolute GGUF paths, or set LOCALMIND_MODELS_CONFIG."
    )
MODELS = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))

binary_env = os.environ.get("LOCALMIND_LLAMA_SERVER")
if binary_env:
    BINARIES = [Path(binary_env)]
else:
    candidates = [
        Path("/Applications/LocalMind.app/Contents/Resources/engine/bin/llama-server-next"),
        Path("/Applications/LocalMind.app/Contents/Resources/engine/bin/llama-server"),
        Path("/opt/homebrew/bin/llama-server"),
    ]
    BINARIES = [p for p in candidates if p.exists()]
EXTRA_SERVER_ARGS = shlex.split(os.environ.get("LOCALMIND_EXTRA_SERVER_ARGS", ""))

BASE_TOOLS = [
    {"type":"function","function":{"name":"memory_save","description":"Guarda un hecho o preferencia del usuario en la memoria persistente.","parameters":{"type":"object","properties":{"title":{"type":"string"},"content":{"type":"string"},"path":{"type":"string"}},"required":["title","content"]}}},
    {"type":"function","function":{"name":"web_search","description":"Busca información actualizada en internet.","parameters":{"type":"object","properties":{"query":{"type":"string"}},"required":["query"]}}},
    {"type":"function","function":{"name":"fs_read","description":"Lee el contenido de un archivo de texto del disco.","parameters":{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}}},
    {"type":"function","function":{"name":"fs_write","description":"Crea o sobrescribe un archivo de texto en disco.","parameters":{"type":"object","properties":{"path":{"type":"string"},"content":{"type":"string"}},"required":["path","content"]}}},
]
NOISE_TOOL_NAMES = ["calendar_create", "mail_send", "web_scrape", "news_radar", "artifact_create", "agent_plan", "knowledge_search", "fs_list"]
HARD_TOOLS = BASE_TOOLS + [
    {"type":"function","function":{"name":name,"description":f"Herramienta del sistema {name}.","parameters":{"type":"object","properties":{"input":{"type":"string"}}}}}
    for name in NOISE_TOOL_NAMES
]

BASE_SCENARIOS = [
    {"name":"memoria_simple","prompt":"Guarda en memoria que mi editor favorito es Xcode.","expect":["memory_save"],"required":["title","content"]},
    {"name":"busqueda_web","prompt":"Busca en internet qué tiempo hace hoy en Bogotá.","expect":["web_search"],"required":["query"]},
    {"name":"lectura_archivo","prompt":"Lee el archivo /tmp/nota.txt y dime qué dice.","expect":["fs_read"],"required":["path"]},
    {"name":"escritura_archivo","prompt":"Crea un archivo /tmp/hola.txt que diga exactamente: hola mundo","expect":["fs_write"],"required":["path","content"]},
    {"name":"memoria_con_ruta","prompt":"Recuerda en user/comida que mi plato favorito es la bandeja paisa.","expect":["memory_save"],"required":["title","content"]},
    {"name":"sin_herramienta","prompt":"¿Cuál es la capital de Francia? Respóndeme directamente.","expect":[],"required":[]},
]
HARD_SCENARIOS = [
    {"name":"inferencia_memoria","prompt":"oye, no quiero olvidar que la reunión con Alex es el martes a las 3pm","expect":["memory_save"],"required":["title","content"]},
    {"name":"seleccion_correcta","prompt":"¿qué pasó hoy con el precio del dólar en Colombia?","expect":["web_search","news_radar"],"required":[]},
    {"name":"contenido_exacto","prompt":"Anótame en /tmp/lista.txt estas compras: arroz, café, panela","expect":["fs_write"],"required":["path","content"]},
    {"name":"trampa_sin_tool","prompt":"¿para qué sirve el archivo AGENTS.md en un proyecto de software?","expect":[],"required":[]},
    {"name":"trampa_retorica","prompt":"¿tú crees que algún día las IA locales lean archivos tan bien como las de la nube?","expect":[],"required":[]},
]

SYSTEM_SIMPLE = "Eres un asistente local con herramientas. Cuando el usuario pida algo que requiera una herramienta, úsala directamente. Responde en español."
SYSTEM_HARD = SYSTEM_SIMPLE + "\n[MEMORIA] Usuario: localmind, Bogotá. Editor favorito: Xcode. Proyecto actual: LocalMind."


def unix_http(sock_path, method, path, payload=None, timeout=180):
    body = b""
    headers = []
    if payload is not None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    request = [
        f"{method} {path} HTTP/1.1",
        "Host: localhost",
        "Accept: application/json",
        "Connection: close",
    ]
    if payload is not None:
        request += ["Content-Type: application/json", f"Content-Length: {len(body)}"]
    raw = ("\r\n".join(request) + "\r\n\r\n").encode("ascii") + body
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        s.connect(sock_path)
        s.sendall(raw)
        chunks = []
        while True:
            try:
                chunk = s.recv(65536)
            except socket.timeout:
                raise TimeoutError(f"timeout leyendo respuesta de {path}")
            if not chunk:
                break
            chunks.append(chunk)
    finally:
        try: s.close()
        except Exception: pass
    data = b"".join(chunks)
    split = data.find(b"\r\n\r\n")
    if split < 0:
        raise RuntimeError("respuesta HTTP inválida: " + data[:300].decode("utf-8", "replace"))
    head = data[:split].decode("iso-8859-1", "replace")
    body = data[split+4:]
    lines = head.split("\r\n")
    status = int(lines[0].split()[1]) if len(lines[0].split()) >= 2 else 0
    hdrs = {}
    for line in lines[1:]:
        if ":" in line:
            k,v=line.split(":",1)
            hdrs[k.strip().lower()] = v.strip()
    if "chunked" in hdrs.get("transfer-encoding", "").lower():
        body = decode_chunked(body)
    elif "content-length" in hdrs:
        body = body[:int(hdrs["content-length"])]
    return status, hdrs, body


def decode_chunked(data):
    out = bytearray()
    pos = 0
    while True:
        end = data.find(b"\r\n", pos)
        if end < 0: break
        line = data[pos:end].split(b";",1)[0].strip()
        try:
            n = int(line, 16)
        except ValueError:
            break
        pos = end + 2
        if n == 0:
            break
        out += data[pos:pos+n]
        pos += n + 2
    return bytes(out)


def rss_kib(pid):
    try:
        r = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True, timeout=2)
        return int(r.stdout.strip() or 0)
    except Exception:
        return 0


class MemoryMonitor:
    def __init__(self, pid):
        self.pid = pid
        self.peak_kib = 0
        self.samples = []
        self.stop_event = threading.Event()
        self.thread = threading.Thread(target=self._run, daemon=True)
    def start(self):
        self.thread.start()
    def _run(self):
        while not self.stop_event.is_set():
            v = rss_kib(self.pid)
            if v:
                self.peak_kib = max(self.peak_kib, v)
                self.samples.append((time.time(), v))
            time.sleep(0.5)
    def stop(self):
        self.stop_event.set()
        self.thread.join(timeout=2)
    @property
    def peak_gb(self):
        return round(self.peak_kib / 1024 / 1024, 2)


class Server:
    def __init__(self, model, context=16384):
        self.model = model
        self.context = context
        self.sock = f"/tmp/lm-tourney-{model['key']}-{os.getpid()}.sock"
        self.log = OUT / f"{model['key']}.server.log"
        self.proc = None
        self.binary = None
        self.monitor = None
        self.started_at = None
        self.ready_seconds = None
    def launch(self):
        errors=[]
        for binary in BINARIES:
            try:
                self._launch_binary(binary)
                self.binary=str(binary)
                return
            except Exception as e:
                errors.append(f"{binary}: {e}")
                self.stop()
        raise RuntimeError("No se pudo lanzar el modelo. " + " | ".join(errors))
    def _launch_binary(self, binary):
        try: os.unlink(self.sock)
        except FileNotFoundError: pass
        lf = open(self.log, "wb")
        cmd = [
            str(binary), "-m", self.model["path"],
            "--host", self.sock, "--port", "0", "--jinja",
            "-fa", "on", "-fit", "on", "-np", "1", "--no-warmup",
            "-c", str(self.context), "-ctk", "q8_0", "-ctv", "q8_0", "-kvu", *EXTRA_SERVER_ARGS,
        ]
        self.started_at = time.time()
        self.proc = subprocess.Popen(cmd, stdout=lf, stderr=subprocess.STDOUT, start_new_session=True)
        self.monitor = MemoryMonitor(self.proc.pid)
        self.monitor.start()
        deadline = time.time() + 180
        last_status = None
        while time.time() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(f"proceso salió con código {self.proc.returncode}; log: {self.tail_log(1600)}")
            if os.path.exists(self.sock):
                try:
                    status, _, _ = unix_http(self.sock, "GET", "/health", timeout=3)
                    last_status = status
                    if status == 200:
                        self.ready_seconds = round(time.time() - self.started_at, 2)
                        return
                except Exception:
                    pass
            time.sleep(1)
        raise RuntimeError(f"servidor no quedó ready in 180s (último health {last_status}); log: {self.tail_log(1600)}")
    def tail_log(self, n=1200):
        try:
            txt = self.log.read_text(errors="replace")
            return txt[-n:].replace("\n", " / ")
        except Exception:
            return ""
    def chat(self, messages, tools=None, temperature=0.2, max_tokens=512, enable_thinking=False):
        payload = {
            "messages": messages,
            "temperature": temperature,
            "max_tokens": max_tokens,
            "repeat_penalty": 1.08,
            "cache_prompt": True,
            "stream": False,
            "chat_template_kwargs": {
                "enable_thinking": enable_thinking,
                "reasoning_effort": "medium" if enable_thinking else "low",
            },
        }
        if tools:
            payload["tools"] = tools
            payload["tool_choice"] = "auto"
        started = time.time()
        status, _, body = unix_http(self.sock, "POST", "/v1/chat/completions", payload=payload, timeout=240)
        elapsed = time.time() - started
        if status != 200:
            raise RuntimeError(f"HTTP {status}: {body[:1000].decode('utf-8','replace')}")
        data = json.loads(body.decode("utf-8"))
        return data, elapsed
    def stop(self):
        if self.monitor:
            self.monitor.stop()
        if self.proc and self.proc.poll() is None:
            try:
                os.killpg(self.proc.pid, signal.SIGTERM)
                self.proc.wait(timeout=8)
            except Exception:
                try:
                    os.killpg(self.proc.pid, signal.SIGKILL)
                except Exception:
                    pass
        self.proc = None
        try: os.unlink(self.sock)
        except FileNotFoundError: pass


def parse_args_json(raw):
    if isinstance(raw, dict): return raw
    if not isinstance(raw, str): return {}
    try: return json.loads(raw)
    except Exception:
        m = re.search(r"\{.*\}", raw, re.S)
        if m:
            try: return json.loads(m.group(0))
            except Exception: return {}
    return {}


def classify(scenario, response):
    choice = (response.get("choices") or [{}])[0]
    msg = choice.get("message") or {}
    content = msg.get("content") or ""
    if isinstance(content, list):
        content = "".join(part.get("text","") if isinstance(part,dict) else str(part) for part in content)
    calls = msg.get("tool_calls") or []
    expected = scenario["expect"]
    if calls:
        first = calls[0]
        fn = first.get("function") or {}
        name = fn.get("name") or first.get("name") or ""
        args = parse_args_json(fn.get("arguments") or first.get("arguments") or "{}")
        if not expected:
            outcome = "wrong_tool"
        elif name not in expected:
            outcome = "wrong_tool"
        elif not all(k in args and args[k] not in (None, "") for k in scenario["required"]):
            outcome = "bad_args"
        else:
            outcome = "correct"
        detail = f"{name}({json.dumps(args, ensure_ascii=False)[:180]})"
    else:
        low = content.lower()
        text_tool = any(x in low for x in ["<tool_call>", "<|dsml|", "memory_save(", "web_search(", "fs_read(", "fs_write("])
        if not expected:
            outcome = "correct"
            detail = "abstención correcta"
        elif text_tool:
            outcome = "text_tool_leak"
            detail = content[:180].replace("\n", " ")
        else:
            outcome = "no_call"
            detail = content[:180].replace("\n", " ")
    return outcome, detail, content


def run_chat_eval(server, scenarios, tools, system_prompt, temperature, reps, suite):
    rows=[]
    for sc in scenarios:
        for rep in range(reps):
            messages=[{"role":"system","content":system_prompt},{"role":"user","content":sc["prompt"]}]
            row={"suite":suite,"scenario":sc["name"],"rep":rep,"temperature":temperature}
            try:
                response, elapsed = server.chat(messages, tools=tools, temperature=temperature, max_tokens=420)
                outcome, detail, content = classify(sc,response)
                usage=response.get("usage") or {}
                row.update({
                    "outcome":outcome,"detail":detail,"elapsed_s":round(elapsed,2),
                    "prompt_tokens":usage.get("prompt_tokens"),"completion_tokens":usage.get("completion_tokens"),
                    "total_tokens":usage.get("total_tokens"),"content":content[:1000],
                })
            except Exception as e:
                row.update({"outcome":"error","detail":str(e)[:240],"elapsed_s":None,"content":""})
            rows.append(row)
    return rows


def score_rows(rows):
    total=len(rows)
    correct=sum(1 for r in rows if r["outcome"]=="correct")
    text=sum(1 for r in rows if r["outcome"]=="text_tool_leak")
    errors=sum(1 for r in rows if r["outcome"]=="error")
    return {"total":total,"correct":correct,"usable_with_repair":correct+text,"errors":errors,"accuracy":round(100*correct/max(total,1),1),"usable_accuracy":round(100*(correct+text)/max(total,1),1)}


def run_speed_probe(server):
    prompt = "Explica en español, en aproximadamente 220 palabras, cómo diseñarías un sistema de caché concurrente en Swift 6 sin condiciones de carrera. Sé concreto y no uses listas enormes."
    messages=[{"role":"user","content":prompt}]
    response, elapsed = server.chat(messages, tools=None, temperature=0.2, max_tokens=360)
    usage=response.get("usage") or {}
    completion=usage.get("completion_tokens") or 0
    tps=completion/elapsed if elapsed else None
    content=((response.get("choices") or [{}])[0].get("message") or {}).get("content") or ""
    return {"elapsed_s":round(elapsed,2),"completion_tokens":completion,"wall_tps":round(tps,2) if tps else None,"usage":usage,"sample":content[:700]}


def swift_rubric(text, kind):
    low=text.lower()
    if kind=="actor":
        checks={
            "uses_actor":"actor" in low,
            "private_state":"private var" in low or "private(set)" in low,
            "no_taskgroup_noise":"taskgroup" not in low and "taskgroup" not in low,
            "returns_value":"return" in low,
        }
    else:
        checks={
            "names_double":"double" in low,
            "names_dictionary":"[string: double]" in low or "[string:double]" in low,
            "mentions_type_mismatch":"tipo" in low or "type" in low or "mismatch" in low,
            "suggests_cache_key_or_shape":"querycache" in low and ("firma" in low or "signature" in low or "key" in low or "clave" in low or "diccionario" in low),
        }
    pts=sum(1 for v in checks.values() if v)
    return pts, len(checks), checks


def run_swift_probes(server):
    probes=[]
    p1="Responde solo con código Swift 6 correcto y conciso: implementa un contador concurrente seguro que pueda incrementarse desde múltiples tasks y devolver el nuevo valor. No uses explicaciones."
    p2="""Diagnostica este error de diseño Swift 6 y propone la corrección más pequeña. Tengo `QueryCache<String, Double>` que devuelve un `Double` para una key, pero en `MissionPlanner` intento asignar ese resultado a `[String: Double]` porque necesito totales por misión. Además las consultas son concurrentes y quiero coalescer por firma de misión. Explica el error de tipo y muestra un esqueleto compilable de la solución usando actor isolation correcta. Máximo 120 líneas."""
    for idx,(prompt,kind) in enumerate([(p1,"actor"),(p2,"mission_types")],1):
        row={"probe":kind}
        try:
            response,elapsed=server.chat([{"role":"user","content":prompt}],tools=None,temperature=0.0,max_tokens=1000)
            content=((response.get("choices") or [{}])[0].get("message") or {}).get("content") or ""
            pts,total,checks=swift_rubric(content,kind)
            usage=response.get("usage") or {}
            row.update({"elapsed_s":round(elapsed,2),"content":content,"rubric_points":pts,"rubric_total":total,"checks":checks,"usage":usage})
        except Exception as e:
            row.update({"error":str(e),"rubric_points":0,"rubric_total":4,"content":""})
        probes.append(row)
    return probes


def benchmark_model(model):
    result={"model":model,"started_at":datetime.now().isoformat(),"context":16384}
    server=Server(model)
    try:
        server.launch()
        result["server"]={
            "binary":server.binary,
            "ready_seconds":server.ready_seconds,
            "pid":server.proc.pid if server.proc else None,
        }
        print(f"[{model['key']}] ready in {server.ready_seconds}s con {server.binary}", flush=True)
        base=run_chat_eval(server, BASE_SCENARIOS, BASE_TOOLS, SYSTEM_SIMPLE, temperature=0.2, reps=1, suite="tool_baseline")
        hard=run_chat_eval(server, HARD_SCENARIOS, HARD_TOOLS, SYSTEM_HARD, temperature=0.7, reps=2, suite="tool_hard")
        speed=run_speed_probe(server)
        swift=run_swift_probes(server)
        result.update({
            "tool_baseline":base,
            "tool_hard":hard,
            "tool_baseline_score":score_rows(base),
            "tool_hard_score":score_rows(hard),
            "speed_probe":speed,
            "swift_probes":swift,
            "swift_rubric_total":sum(p.get("rubric_points",0) for p in swift),
            "swift_rubric_possible":sum(p.get("rubric_total",4) for p in swift),
            "memory_peak_gb":server.monitor.peak_gb if server.monitor else None,
        })
    except Exception as e:
        result["fatal_error"]=str(e)
        result["traceback"]=traceback.format_exc()[-2000:]
    finally:
        server.stop()
    out=OUT / f"{model['key']}.json"
    out.write_text(json.dumps(result,ensure_ascii=False,indent=2),encoding="utf-8")
    print(f"[{model['key']}] finished -> {out}", flush=True)
    return result


def summarize(results):
    lines=[]
    lines.append("# GGUF model screening — screening crudo de modelos\n")
    lines.append(f"Fecha: {datetime.now().isoformat()}\n")
    lines.append("Contexto de prueba: 16K, KV q8_0, `-fit on`, `--jinja`, una ranura, mismo binario cuando sea posible.\n")
    lines.append("| Modelo | Arranque s | RAM pico GB | Tools base | Tools hard | Swift rubric | tok/s probe |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|")
    for r in results:
        if "fatal_error" in r:
            lines.append(f"| {r['model']['label']} | ERROR | ERROR | ERROR | ERROR | ERROR | ERROR |")
            continue
        bs=r.get("tool_baseline_score",{})
        hs=r.get("tool_hard_score",{})
        sp=r.get("speed_probe",{})
        lines.append("| {label} | {ready} | {ram} | {bc}/{bt} ({bp}%) | {hc}/{ht} ({hp}%) | {sr}/{spos} | {tps} |".format(
            label=r["model"]["label"],
            ready=(r.get("server") or {}).get("ready_seconds"),
            ram=r.get("memory_peak_gb"),
            bc=bs.get("correct"),bt=bs.get("total"),bp=bs.get("accuracy"),
            hc=hs.get("correct"),ht=hs.get("total"),hp=hs.get("accuracy"),
            sr=r.get("swift_rubric_total"),spos=r.get("swift_rubric_possible"),
            tps=sp.get("wall_tps"),
        ))
    lines.append("\n## Notas importantes\n")
    lines.append("- `Tools base/hard` cuentan solo tool calls nativos correctos. `text_tool_leak` se reporta en los JSON pero no cuenta como correcto aquí.")
    lines.append("- El rubric Swift es una criba automática muy simple; las respuestas completas están en los JSON para auditoría manual.")
    lines.append("- La velocidad es wall-clock de una sola generación, no un benchmark exhaustivo de prefill/decode.")
    lines.append("- Esta es una criba de modelos. El ganador debe pasar después por el harness agéntico real de LocalMind.")
    (OUT/"SUMMARY.md").write_text("\n".join(lines),encoding="utf-8")
    return "\n".join(lines)


def main():
    keys=set(sys.argv[1:])
    models=[m for m in MODELS if not keys or m["key"] in keys]
    missing=[m["path"] for m in models if not Path(m["path"]).exists()]
    if missing:
        print("Missing models:\n"+"\n".join(missing),file=sys.stderr)
        return 2
    results=[]
    for model in models:
        print(f"\n=== evaluating {model['label']} ===",flush=True)
        results.append(benchmark_model(model))
    (OUT/"all_results.json").write_text(json.dumps(results,ensure_ascii=False,indent=2),encoding="utf-8")
    print("\n"+summarize(results),flush=True)
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
