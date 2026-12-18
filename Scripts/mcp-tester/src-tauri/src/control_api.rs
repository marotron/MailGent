//! Loopback HTTP control API so an agent can drive the tester without clicking.
//! Bind is 127.0.0.1 only. Bearer stays in memory and is never returned.

use crate::{CallResult, ConnectResult, McpTool};
use serde::Serialize;
use serde_json::{json, Value};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{AppHandle, Emitter, Manager};

pub const DEFAULT_CONTROL_PORT: u16 = 8789;
const MAX_BODY_BYTES: usize = 1_048_576;
const SOFT_AWAIT_ASK: u64 = 25;
const SOFT_AWAIT_PROPOSE: u64 = 60;

#[derive(Clone)]
pub struct ControlStore {
    inner: Arc<Mutex<ControlState>>,
    gate: Arc<Mutex<()>>,
}

struct ControlState {
    url: String,
    bearer: String,
    connected: bool,
    server_info: Value,
    tools: Vec<McpTool>,
    last_ask_id: Option<String>,
    last_proposal_id: Option<String>,
    in_flight: bool,
    listening: bool,
    control_url: String,
    calls: Vec<ControlCall>,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct ControlCall {
    seq: u64,
    at: String,
    tool: String,
    arguments: Value,
    ok: bool,
    elapsed_ms: u64,
    payload: Value,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ControlInfo {
    pub control_url: String,
    pub listening: bool,
    pub connected: bool,
}

impl ControlStore {
    pub fn new() -> Self {
        let port = control_port();
        Self {
            inner: Arc::new(Mutex::new(ControlState {
                url: std::env::var("MAILGENT_MCP_URL")
                    .unwrap_or_else(|_| crate::DEFAULT_URL.to_string()),
                bearer: std::env::var("MAILGENT_BEARER").unwrap_or_default(),
                connected: false,
                server_info: Value::Null,
                tools: Vec::new(),
                last_ask_id: None,
                last_proposal_id: None,
                in_flight: false,
                listening: false,
                control_url: format!("http://127.0.0.1:{port}"),
                calls: Vec::new(),
            })),
            gate: Arc::new(Mutex::new(())),
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, ControlState> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
}

pub fn control_port() -> u16 {
    std::env::var("MAILGENT_TESTER_CONTROL_PORT")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(DEFAULT_CONTROL_PORT)
}

pub fn start(app: AppHandle) {
    let store = app.state::<ControlStore>().inner.clone();
    let gate = app.state::<ControlStore>().gate.clone();
    let port = control_port();
    let listener = match TcpListener::bind(("127.0.0.1", port)) {
        Ok(listener) => listener,
        Err(err) => {
            eprintln!("mcp-tester control API bind 127.0.0.1:{port} failed: {err}");
            return;
        }
    };
    {
        let mut state = store.lock().unwrap_or_else(|e| e.into_inner());
        state.listening = true;
        state.control_url = format!("http://127.0.0.1:{port}");
    }
    eprintln!("mcp-tester control API http://127.0.0.1:{port}");
    std::thread::Builder::new()
        .name("mcp-tester-control".into())
        .spawn(move || serve(listener, app, store, gate))
        .expect("start tester control API thread");
}

fn serve(
    listener: TcpListener,
    app: AppHandle,
    store: Arc<Mutex<ControlState>>,
    gate: Arc<Mutex<()>>,
) {
    for incoming in listener.incoming() {
        let Ok(stream) = incoming else { continue };
        let app = app.clone();
        let store = store.clone();
        let gate = gate.clone();
        std::thread::spawn(move || {
            let _ = handle_client(stream, Some(app), store, gate);
        });
    }
}

fn handle_client(
    mut stream: TcpStream,
    app: Option<AppHandle>,
    store: Arc<Mutex<ControlState>>,
    gate: Arc<Mutex<()>>,
) -> std::io::Result<()> {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(30)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(30)));
    let (status, body) = match read_request(&mut stream) {
        Ok((method, path, payload)) => dispatch(&method, &path, &payload, app.as_ref(), &store, &gate),
        Err(err) => (400, json!({ "ok": false, "error": err })),
    };
    write_response(&mut stream, status, &body)
}

fn dispatch(
    method: &str,
    path: &str,
    payload: &[u8],
    app: Option<&AppHandle>,
    store: &Arc<Mutex<ControlState>>,
    gate: &Arc<Mutex<()>>,
) -> (u16, Value) {
    let path = path.split('?').next().unwrap_or(path);
    match (method, path) {
        ("GET", "/health") | ("GET", "/") => (200, health_json(store)),
        ("GET", "/tools") => (200, tools_json(store)),
        ("GET", "/session") => (200, session_json(store)),
        ("POST", "/connect") => {
            let body = parse_json_body(payload);
            match body {
                Ok(value) => connect_route(value, app, store, gate),
                Err(err) => (400, json!({ "ok": false, "error": err })),
            }
        }
        ("POST", "/call") => {
            let body = parse_json_body(payload);
            match body {
                Ok(value) => call_route(value, app, store, gate),
                Err(err) => (400, json!({ "ok": false, "error": err })),
            }
        }
        ("POST", "/clear") => {
            store.lock().unwrap_or_else(|e| e.into_inner()).calls.clear();
            if let Some(app) = app {
                let _ = app.emit("control-clear", ());
            }
            (200, json!({ "ok": true }))
        }
        _ => (404, json!({ "ok": false, "error": "not found" })),
    }
}

fn health_json(store: &Arc<Mutex<ControlState>>) -> Value {
    let state = store.lock().unwrap_or_else(|e| e.into_inner());
    json!({
        "ok": true,
        "listening": state.listening,
        "controlUrl": state.control_url,
        "connected": state.connected,
        "url": state.url,
        "hasBearer": !state.bearer.is_empty(),
        "serverInfo": state.server_info,
        "toolCount": state.tools.len(),
        "lastAskId": state.last_ask_id,
        "lastProposalId": state.last_proposal_id,
        "inFlight": state.in_flight,
        "callCount": state.calls.len(),
    })
}

fn tools_json(store: &Arc<Mutex<ControlState>>) -> Value {
    let state = store.lock().unwrap_or_else(|e| e.into_inner());
    json!({
        "ok": true,
        "connected": state.connected,
        "tools": state.tools,
    })
}

fn session_json(store: &Arc<Mutex<ControlState>>) -> Value {
    let state = store.lock().unwrap_or_else(|e| e.into_inner());
    let total = state.calls.len();
    let failed = state.calls.iter().filter(|c| !c.ok).count();
    let passed = total.saturating_sub(failed);
    json!({
        "ok": true,
        "format": "mailgent-mcp-tester-session/v2",
        "connected": state.connected,
        "lastAskId": state.last_ask_id,
        "lastProposalId": state.last_proposal_id,
        "summary": {
            "total": total,
            "passed": passed,
            "failed": failed,
            "ok": total > 0 && failed == 0,
            "verdict": if total == 0 { "EMPTY" } else if failed == 0 { "PASS" } else { "FAIL" },
        },
        "calls": state.calls,
    })
}

fn connect_route(
    body: Value,
    app: Option<&AppHandle>,
    store: &Arc<Mutex<ControlState>>,
    gate: &Arc<Mutex<()>>,
) -> (u16, Value) {
    let _guard = gate.lock().unwrap_or_else(|e| e.into_inner());
    set_in_flight(store, true);
    emit_busy(app, true, "Connecting…");

    let url = body
        .get("url")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| store.lock().unwrap_or_else(|e| e.into_inner()).url.clone());
    let bearer = resolve_bearer(body.get("bearer").and_then(|v| v.as_str()), store);

    let result = tauri::async_runtime::block_on(crate::connect_mcp(url.clone(), bearer.clone()));
    set_in_flight(store, false);
    emit_busy(app, false, "");

    match result {
        Ok(connected) => {
            remember_connect(store, url.clone(), bearer, &connected);
            if let Some(app) = app {
                let _ = app.emit(
                    "control-connect",
                    json!({
                        "url": url,
                        "result": connected,
                    }),
                );
            }
            (
                200,
                json!({
                    "ok": true,
                    "serverInfo": connected.server_info,
                    "tools": connected.tools,
                    "initialize": connected.initialize,
                }),
            )
        }
        Err(err) => {
            let mut state = store.lock().unwrap_or_else(|e| e.into_inner());
            state.connected = false;
            if let Some(app) = app {
                let _ = app.emit("control-connect-error", json!({ "error": err }));
            }
            (502, json!({ "ok": false, "error": err }))
        }
    }
}

fn call_route(
    body: Value,
    app: Option<&AppHandle>,
    store: &Arc<Mutex<ControlState>>,
    gate: &Arc<Mutex<()>>,
) -> (u16, Value) {
    let name = match body.get("name").and_then(|v| v.as_str()).map(str::trim) {
        Some(name) if !name.is_empty() => name.to_string(),
        _ => return (400, json!({ "ok": false, "error": "name required" })),
    };
    let mut arguments = body.get("arguments").cloned().unwrap_or_else(|| json!({}));
    if !arguments.is_object() {
        return (400, json!({ "ok": false, "error": "arguments must be a JSON object" }));
    }
    fill_call_defaults(&name, &mut arguments, store);
    let timeout_secs = body.get("timeoutSecs").and_then(|v| v.as_u64());

    let _guard = gate.lock().unwrap_or_else(|e| e.into_inner());
    if !store.lock().unwrap_or_else(|e| e.into_inner()).connected {
        let url = store.lock().unwrap_or_else(|e| e.into_inner()).url.clone();
        let bearer = resolve_bearer(None, store);
        match tauri::async_runtime::block_on(crate::connect_mcp(url.clone(), bearer.clone())) {
            Ok(connected) => {
                remember_connect(store, url.clone(), bearer, &connected);
                if let Some(app) = app {
                    let _ = app.emit(
                        "control-connect",
                        json!({ "url": url, "result": connected }),
                    );
                }
            }
            Err(err) => return (502, json!({ "ok": false, "error": err })),
        }
    }

    set_in_flight(store, true);
    emit_busy(app, true, &name);

    let (url, bearer) = {
        let state = store.lock().unwrap_or_else(|e| e.into_inner());
        (state.url.clone(), empty_to_none(&state.bearer))
    };
    let result = tauri::async_runtime::block_on(crate::invoke_mcp_tool(
        url,
        bearer,
        name.clone(),
        arguments.clone(),
        timeout_secs,
    ));
    set_in_flight(store, false);
    emit_busy(app, false, "");

    match result {
        Ok(call) => {
            record_call(store, &name, arguments.clone(), &call);
            if let Some(app) = app {
                let _ = app.emit(
                    "control-call",
                    json!({
                        "name": name,
                        "arguments": arguments,
                        "result": call,
                    }),
                );
            }
            (
                200,
                json!({
                    "ok": !call.is_error,
                    "isError": call.is_error,
                    "elapsedMs": call.elapsed_ms,
                    "payload": call.payload,
                    "rpc": call.rpc,
                }),
            )
        }
        Err(err) => {
            record_error(store, &name, arguments.clone(), &err);
            if let Some(app) = app {
                let _ = app.emit(
                    "control-call",
                    json!({
                        "name": name,
                        "arguments": arguments,
                        "error": err,
                    }),
                );
            }
            (502, json!({ "ok": false, "error": err }))
        }
    }
}

fn fill_call_defaults(name: &str, arguments: &mut Value, store: &Arc<Mutex<ControlState>>) {
    let Some(obj) = arguments.as_object_mut() else { return };
    if name == "await_ask" {
        if !obj.contains_key("timeout") {
            obj.insert("timeout".into(), json!(SOFT_AWAIT_ASK));
        }
        if !obj.contains_key("askId") {
            if let Some(id) = store
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .last_ask_id
                .clone()
            {
                obj.insert("askId".into(), json!(id));
            }
        }
    }
    if name == "await_propose_send" {
        if !obj.contains_key("timeout") {
            obj.insert("timeout".into(), json!(SOFT_AWAIT_PROPOSE));
        }
        if !obj.contains_key("proposalId") {
            if let Some(id) = store
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .last_proposal_id
                .clone()
            {
                obj.insert("proposalId".into(), json!(id));
            }
        }
    }
}

pub fn remember_gui_connect(store: &ControlStore, url: String, bearer: Option<String>, result: &ConnectResult) {
    remember_connect(&store.inner, url, bearer, result);
}

pub fn remember_gui_call(store: &ControlStore, name: &str, arguments: Value, result: &CallResult) {
    record_call(&store.inner, name, arguments, result);
}

pub fn remember_gui_error(store: &ControlStore, name: &str, arguments: Value, error: &str) {
    record_error(&store.inner, name, arguments, error);
}

pub fn remember_gui_clear(store: &ControlStore) {
    store.lock().calls.clear();
}

pub fn stored_bearer(store: &ControlStore) -> Option<String> {
    empty_to_none(&store.lock().bearer)
}

pub fn stored_url(store: &ControlStore) -> String {
    store.lock().url.clone()
}

fn remember_connect(
    store: &Arc<Mutex<ControlState>>,
    url: String,
    bearer: Option<String>,
    result: &ConnectResult,
) {
    let mut state = store.lock().unwrap_or_else(|e| e.into_inner());
    state.url = url;
    if let Some(token) = bearer.filter(|t| !t.is_empty()) {
        state.bearer = token;
    }
    state.connected = true;
    state.server_info = result.server_info.clone();
    state.tools = result.tools.clone();
}

fn record_call(store: &Arc<Mutex<ControlState>>, name: &str, arguments: Value, result: &CallResult) {
    let mut state = store.lock().unwrap_or_else(|e| e.into_inner());
    remember_ids(&mut state, &result.payload);
    let seq = state.calls.last().map(|c| c.seq + 1).unwrap_or(1);
    state.calls.push(ControlCall {
        seq,
        at: iso_now(),
        tool: name.to_string(),
        arguments,
        ok: !result.is_error,
        elapsed_ms: result.elapsed_ms,
        payload: result.payload.clone(),
    });
    if state.calls.len() > 50 {
        let drop = state.calls.len() - 50;
        state.calls.drain(0..drop);
    }
}

fn record_error(store: &Arc<Mutex<ControlState>>, name: &str, arguments: Value, error: &str) {
    let mut state = store.lock().unwrap_or_else(|e| e.into_inner());
    let seq = state.calls.last().map(|c| c.seq + 1).unwrap_or(1);
    state.calls.push(ControlCall {
        seq,
        at: iso_now(),
        tool: name.to_string(),
        arguments,
        ok: false,
        elapsed_ms: 0,
        payload: json!({ "error": error }),
    });
}

fn remember_ids(state: &mut ControlState, payload: &Value) {
    if let Some(id) = payload.get("askId").and_then(|v| v.as_str()) {
        state.last_ask_id = Some(id.to_string());
    }
    if let Some(id) = payload.get("proposalId").and_then(|v| v.as_str()) {
        state.last_proposal_id = Some(id.to_string());
    }
}

fn resolve_bearer(requested: Option<&str>, store: &Arc<Mutex<ControlState>>) -> Option<String> {
    if let Some(token) = requested.map(str::trim).filter(|t| !t.is_empty()) {
        return Some(token.to_string());
    }
    let stored = store.lock().unwrap_or_else(|e| e.into_inner()).bearer.clone();
    empty_to_none(&stored).or_else(|| empty_to_none(&std::env::var("MAILGENT_BEARER").unwrap_or_default()))
}

fn empty_to_none(value: &str) -> Option<String> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

fn set_in_flight(store: &Arc<Mutex<ControlState>>, busy: bool) {
    store.lock().unwrap_or_else(|e| e.into_inner()).in_flight = busy;
}

fn emit_busy(app: Option<&AppHandle>, busy: bool, label: &str) {
    if let Some(app) = app {
        let _ = app.emit("control-busy", json!({ "busy": busy, "label": label }));
    }
}

fn parse_json_body(payload: &[u8]) -> Result<Value, String> {
    if payload.is_empty() {
        return Ok(json!({}));
    }
    serde_json::from_slice(payload).map_err(|e| format!("bad JSON: {e}"))
}

pub fn read_request(stream: &mut TcpStream) -> Result<(String, String, Vec<u8>), String> {
    let mut buf = Vec::new();
    let mut tmp = [0u8; 1024];
    loop {
        let n = stream.read(&mut tmp).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        buf.extend_from_slice(&tmp[..n]);
        if buf.windows(4).any(|w| w == b"\r\n\r\n") {
            break;
        }
        if buf.len() > 16_384 {
            return Err("headers too large".into());
        }
    }
    parse_request_bytes(&mut buf, stream)
}

fn parse_request_bytes(
    buf: &mut Vec<u8>,
    stream: &mut TcpStream,
) -> Result<(String, String, Vec<u8>), String> {
    let (method, path, content_length, header_end) = parse_headers(buf)?;
    let mut body = buf[header_end + 4..].to_vec();
    while body.len() < content_length {
        let mut tmp = vec![0u8; content_length - body.len()];
        let n = stream.read(&mut tmp).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        body.extend_from_slice(&tmp[..n]);
    }
    if body.len() < content_length {
        return Err("incomplete body".into());
    }
    body.truncate(content_length);
    Ok((method, path, body))
}

fn parse_headers(buf: &[u8]) -> Result<(String, String, usize, usize), String> {
    let header_end = buf
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .ok_or_else(|| "incomplete request".to_string())?;
    let header_text = std::str::from_utf8(&buf[..header_end]).map_err(|_| "headers not utf-8")?;
    let mut lines = header_text.split("\r\n");
    let request_line = lines.next().ok_or_else(|| "missing request line".to_string())?;
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("").to_string();
    let path = parts.next().unwrap_or("").to_string();
    if method.is_empty() || path.is_empty() {
        return Err("bad request line".into());
    }
    let mut content_length = 0usize;
    for line in lines {
        let Some((name, value)) = line.split_once(':') else { continue };
        if name.eq_ignore_ascii_case("content-length") {
            content_length = value.trim().parse().map_err(|_| "bad content-length")?;
        }
    }
    if content_length > MAX_BODY_BYTES {
        return Err("body too large".into());
    }
    Ok((method, path, content_length, header_end))
}

#[cfg(test)]
fn parse_complete_request(buf: &[u8]) -> Result<(String, String, Vec<u8>), String> {
    let (method, path, content_length, header_end) = parse_headers(buf)?;
    let body = buf.get(header_end + 4..).unwrap_or(&[]);
    if body.len() < content_length {
        return Err("incomplete body".into());
    }
    Ok((method, path, body[..content_length].to_vec()))
}

fn write_response(stream: &mut TcpStream, status: u16, body: &Value) -> std::io::Result<()> {
    let payload = serde_json::to_vec(body).unwrap_or_else(|_| b"{\"ok\":false}".to_vec());
    let reason = match status {
        200 => "OK",
        400 => "Bad Request",
        404 => "Not Found",
        502 => "Bad Gateway",
        _ => "Error",
    };
    let header = format!(
        "HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        payload.len()
    );
    stream.write_all(header.as_bytes())?;
    stream.write_all(&payload)?;
    stream.flush()
}

fn iso_now() -> String {
    // Local wall time is unnecessary; RFC3339 UTC from UNIX seconds is enough for dogfood logs.
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default();
    format!("{}.{:03}Z", now.as_secs(), now.subsec_millis())
}

#[tauri::command]
pub fn get_control_info(store: tauri::State<ControlStore>) -> ControlInfo {
    let state = store.lock();
    ControlInfo {
        control_url: state.control_url.clone(),
        listening: state.listening,
        connected: state.connected,
    }
}

#[tauri::command]
pub fn clear_control_history(store: tauri::State<ControlStore>) {
    remember_gui_clear(&store);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_post_json_body() {
        let raw = b"POST /call HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 12\r\n\r\n{\"name\":\"x\"}";
        let (method, path, body) = parse_complete_request(raw).unwrap();
        assert_eq!(method, "POST");
        assert_eq!(path, "/call");
        assert_eq!(body, br#"{"name":"x"}"#);
    }

    #[test]
    fn health_omits_bearer() {
        let store = ControlStore::new();
        store.lock().bearer = "secret-token".into();
        store.lock().listening = true;
        let health = health_json(&store.inner);
        let text = health.to_string();
        assert!(!text.contains("secret-token"));
        assert_eq!(health["hasBearer"], true);
        assert_eq!(health["ok"], true);
    }

    #[test]
    fn unknown_route_is_404() {
        let store = ControlStore::new();
        let (status, body) = dispatch("GET", "/nope", b"", None, &store.inner, &store.gate);
        assert_eq!(status, 404);
        assert_eq!(body["ok"], false);
    }
}
