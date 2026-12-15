use rustix::net::sockopt::socket_peercred;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::env;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::unix::fs::{FileTypeExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const MAX_BODY_BYTES: usize = 256 * 1024;
const MAX_UI_LINE_BYTES: usize = 256 * 1024;
const MAX_HEADER_LINE_BYTES: usize = 8192;
const MAX_HEADER_BYTES: usize = 64 * 1024;
const DEFAULT_WEBHOOK_TIMEOUT_SECS: f64 = 60.0;
const HEADER_TIMEOUT_SECS: &str = "x-nono-timeout-secs";

static NEXT_ID: AtomicU64 = AtomicU64::new(1);

fn sanitize(text: &str, limit: usize) -> String {
    let mut out = String::new();
    for ch in text.chars() {
        let code = ch as u32;
        if code < 0x20 || (0x7f..=0x9f).contains(&code) {
            out.push(' ');
        } else {
            out.push(ch);
        }
    }
    let flat = out.split_whitespace().collect::<Vec<_>>().join(" ");
    let chars: Vec<char> = flat.chars().collect();
    if chars.len() <= limit {
        return flat;
    }
    let mut clipped: String = chars[..limit.saturating_sub(1)].iter().collect();
    clipped.push('\u{2026}');
    clipped
}

struct Logger {
    file: Mutex<Option<File>>,
}

impl Logger {
    fn new(path: Option<&Path>) -> io::Result<Self> {
        let file = match path {
            Some(path) => {
                let file = OpenOptions::new()
                    .create(true)
                    .append(true)
                    .mode(0o600)
                    .open(path)?;
                Some(file)
            }
            None => None,
        };
        Ok(Self {
            file: Mutex::new(file),
        })
    }

    fn log(&self, message: &str) {
        let line = format!("{}\n", sanitize(message, 2000));
        if let Ok(mut guard) = self.file.lock() {
            if let Some(file) = guard.as_mut() {
                let _ = file.write_all(line.as_bytes());
                let _ = file.flush();
            }
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Decision {
    Granted,
    GrantedForSession,
    Denied(String),
    DeniedForSession,
}

impl Decision {
    fn to_response(&self) -> String {
        match self {
            Decision::Granted => json!({ "decision": "granted" }),
            Decision::GrantedForSession => json!({ "decision": "granted_session" }),
            Decision::Denied(reason) => json!({ "decision": "denied", "reason": reason }),
            Decision::DeniedForSession => json!({ "decision": "denied_session" }),
        }
        .to_string()
    }
}

struct PendingState {
    decided: bool,
    decision: Option<Decision>,
    client_id: String,
}

struct Pending {
    state: Mutex<PendingState>,
    changed: Condvar,
}

struct ClientEntry {
    id: String,
    writer: Arc<Mutex<UnixStream>>,
}

struct BridgeState {
    clients: Vec<ClientEntry>,
    active_client: Option<String>,
    pending: HashMap<String, Arc<Pending>>,
}

impl BridgeState {
    fn new() -> Self {
        Self {
            clients: Vec::new(),
            active_client: None,
            pending: HashMap::new(),
        }
    }

    fn register_client(&mut self, id: String, writer: Arc<Mutex<UnixStream>>) {
        self.clients.push(ClientEntry {
            id: id.clone(),
            writer,
        });
        self.active_client = Some(id);
    }

    fn unregister_client(&mut self, id: &str) -> Vec<Arc<Pending>> {
        self.clients.retain(|client| client.id != id);
        if self.active_client.as_deref() == Some(id) {
            self.active_client = self.clients.last().map(|client| client.id.clone());
        }
        self.pending
            .values()
            .filter(|pending| {
                pending
                    .state
                    .lock()
                    .map(|state| state.client_id == id)
                    .unwrap_or(false)
            })
            .cloned()
            .collect()
    }

    fn active_writer(&self) -> Option<(String, Arc<Mutex<UnixStream>>)> {
        let active = self.active_client.as_ref()?;
        let client = self.clients.iter().find(|client| client.id == *active)?;
        Some((client.id.clone(), Arc::clone(&client.writer)))
    }

    fn handle_decision(&self, client_id: &str, request_id: &str, decision: Decision) {
        let pending = self
            .pending
            .get(request_id)
            .filter(|pending| {
                pending
                    .state
                    .lock()
                    .map(|state| state.client_id == client_id)
                    .unwrap_or(false)
            })
            .cloned();
        if let Some(pending) = pending {
            if let Ok(mut state) = pending.state.lock() {
                if !state.decided {
                    state.decision = Some(decision);
                    state.decided = true;
                    pending.changed.notify_all();
                }
            }
        }
    }
}

struct Shared {
    state: Mutex<BridgeState>,
    logger: Arc<Logger>,
    peer_mode: PeerMode,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum PeerMode {
    Strict,
    None,
}

fn next_id() -> String {
    let counter = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_nanos() as u64)
        .unwrap_or(0);
    format!("{:x}-{:x}-{:x}", std::process::id(), counter, nanos)
}

fn send_line(writer: &Arc<Mutex<UnixStream>>, payload: &str) -> bool {
    let mut stream = match writer.lock() {
        Ok(stream) => stream,
        Err(_) => return false,
    };
    let mut line = payload.as_bytes().to_vec();
    line.push(b'\n');
    stream.write_all(&line).is_ok() && stream.flush().is_ok()
}

fn request_approval(shared: &Arc<Shared>, backend: &str, request: Value, budget: f64) -> Decision {
    let request_id = next_id();
    let kind = request
        .get("capability_type")
        .and_then(Value::as_str)
        .unwrap_or("unknown");
    let session = request
        .get("session_id")
        .and_then(Value::as_str)
        .unwrap_or("?");
    let summary = sanitize(&format!("{kind} backend={backend} session={session}"), 200);

    let pending = Arc::new(Pending {
        state: Mutex::new(PendingState {
            decided: false,
            decision: None,
            client_id: String::new(),
        }),
        changed: Condvar::new(),
    });

    let writer = {
        let mut state = match shared.state.lock() {
            Ok(state) => state,
            Err(_) => return Decision::Denied("bridge state unavailable".to_string()),
        };
        let Some((client_id, writer)) = state.active_writer() else {
            shared.logger.log(&format!(
                "request {:.8} {summary} denied: no TUI approval client connected",
                request_id
            ));
            return Decision::Denied("no dsh-tui approval client connected".to_string());
        };
        if let Ok(mut pending_state) = pending.state.lock() {
            pending_state.client_id = client_id;
        }
        state
            .pending
            .insert(request_id.clone(), Arc::clone(&pending));
        writer
    };

    let ui_timeout = (budget - 0.5).max(0.2);
    let payload = json!({
        "type": "approval",
        "id": request_id,
        "request": request,
        "backend": backend,
        "timeout_secs": ui_timeout,
    })
    .to_string();
    shared
        .logger
        .log(&format!("request {:.8} {summary} -> TUI", request_id));
    if !send_line(&writer, &payload) {
        if let Ok(mut state) = shared.state.lock() {
            state.pending.remove(&request_id);
        }
        shared.logger.log(&format!(
            "request {:.8} denied: TUI client unreachable",
            request_id
        ));
        return Decision::Denied("TUI approval client unreachable".to_string());
    }

    let deadline = Instant::now() + Duration::from_secs_f64(budget.max(0.2));
    let decision = {
        let mut state = match pending.state.lock() {
            Ok(state) => state,
            Err(_) => return Decision::Denied("pending state unavailable".to_string()),
        };
        while !state.decided {
            let now = Instant::now();
            if now >= deadline {
                break;
            }
            let remaining = deadline.saturating_duration_since(now);
            let (next_state, _timeout) = match pending.changed.wait_timeout(state, remaining) {
                Ok(result) => result,
                Err(_) => return Decision::Denied("pending state unavailable".to_string()),
            };
            state = next_state;
        }
        if state.decided {
            state
                .decision
                .clone()
                .unwrap_or_else(|| Decision::Denied("approval timed out".to_string()))
        } else {
            Decision::Denied("approval request timed out".to_string())
        }
    };

    if let Ok(mut state) = shared.state.lock() {
        state.pending.remove(&request_id);
    }
    match &decision {
        Decision::Granted => shared
            .logger
            .log(&format!("request {:.8} -> granted", request_id)),
        Decision::GrantedForSession => shared
            .logger
            .log(&format!("request {:.8} -> granted for session", request_id)),
        Decision::Denied(reason) => shared
            .logger
            .log(&format!("request {:.8} -> denied ({reason})", request_id)),
        Decision::DeniedForSession => shared
            .logger
            .log(&format!("request {:.8} -> denied for session", request_id)),
    }
    decision
}

fn read_line_limited<R: BufRead>(reader: &mut R, limit: usize) -> io::Result<Option<Vec<u8>>> {
    let mut line = Vec::new();
    let read = reader.read_until(b'\n', &mut line)?;
    if read == 0 {
        return Ok(None);
    }
    if line.len() > limit {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "line exceeds protocol limit",
        ));
    }
    Ok(Some(line))
}

fn write_http_response(stream: &mut UnixStream, status: u16, body: &str) {
    let reason = match status {
        200 => "OK",
        400 => "Bad Request",
        405 => "Method Not Allowed",
        413 => "Payload Too Large",
        500 => "Internal Server Error",
        _ => "Error",
    };
    let response = format!(
        "HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
    let _ = stream.write_all(response.as_bytes());
    let _ = stream.flush();
}

fn denied_body(reason: &str) -> String {
    Decision::Denied(reason.to_string()).to_response()
}

fn handle_webhook(mut stream: UnixStream, shared: Arc<Shared>) {
    let result = handle_webhook_inner(&mut stream, &shared);
    if let Err(error) = result {
        shared
            .logger
            .log(&format!("webhook handler error: {error}"));
        write_http_response(&mut stream, 500, &denied_body("bridge error"));
    }
}

fn handle_webhook_inner(stream: &mut UnixStream, shared: &Arc<Shared>) -> Result<(), String> {
    let read_stream = stream
        .try_clone()
        .map_err(|error| format!("clone stream: {error}"))?;
    let mut reader = BufReader::new(read_stream);

    let first_line = match read_line_limited(&mut reader, MAX_HEADER_LINE_BYTES) {
        Ok(Some(line)) => line,
        Ok(None) => return Ok(()),
        Err(error) => {
            write_http_response(stream, 400, &denied_body("malformed HTTP request"));
            return Err(format!("read request line: {error}"));
        }
    };
    if first_line.iter().all(u8::is_ascii_whitespace) {
        return Ok(());
    }
    let mut head = first_line;
    loop {
        match read_line_limited(&mut reader, MAX_HEADER_LINE_BYTES) {
            Ok(Some(line)) => {
                let blank = line == b"\n" || line == b"\r\n";
                head.extend_from_slice(&line);
                if head.len() > MAX_HEADER_BYTES {
                    write_http_response(stream, 400, &denied_body("malformed HTTP headers"));
                    return Ok(());
                }
                if blank {
                    break;
                }
            }
            Ok(None) => {
                write_http_response(stream, 400, &denied_body("truncated HTTP headers"));
                return Ok(());
            }
            Err(error) => {
                write_http_response(stream, 400, &denied_body("malformed HTTP headers"));
                return Err(format!("read headers: {error}"));
            }
        }
    }

    let mut header_slots = [httparse::EMPTY_HEADER; 64];
    let mut parsed = httparse::Request::new(&mut header_slots);
    match parsed.parse(&head) {
        Ok(httparse::Status::Complete(_)) => {}
        _ => {
            write_http_response(stream, 400, &denied_body("malformed HTTP request"));
            return Ok(());
        }
    }
    if parsed.method != Some("POST") {
        write_http_response(stream, 405, &denied_body("method not allowed"));
        return Ok(());
    }
    let headers: HashMap<String, String> = parsed
        .headers
        .iter()
        .map(|header| {
            (
                header.name.to_ascii_lowercase(),
                String::from_utf8_lossy(header.value).trim().to_string(),
            )
        })
        .collect();

    let content_length = match headers.get("content-length") {
        Some(value) => value
            .parse::<usize>()
            .map_err(|_| "invalid content-length".to_string())?,
        None => 0,
    };
    if content_length > MAX_BODY_BYTES {
        write_http_response(stream, 413, &denied_body("request body too large"));
        return Ok(());
    }
    let mut body = vec![0u8; content_length];
    if content_length > 0 {
        if let Err(error) = reader.read_exact(&mut body) {
            write_http_response(stream, 400, &denied_body("truncated request body"));
            return Err(format!("read body: {error}"));
        }
    }
    let envelope: Value = match std::str::from_utf8(&body)
        .map_err(|error| format!("invalid UTF-8: {error}"))
        .and_then(|text| serde_json::from_str(text).map_err(|error| error.to_string()))
    {
        Ok(envelope) => envelope,
        Err(_) => {
            write_http_response(stream, 400, &denied_body("invalid JSON body"));
            return Ok(());
        }
    };
    let request = match envelope.get("request") {
        Some(Value::Object(map)) => Value::Object(map.clone()),
        _ => {
            write_http_response(stream, 400, &denied_body("malformed approval envelope"));
            return Ok(());
        }
    };
    let backend = envelope
        .get("backend")
        .and_then(Value::as_str)
        .unwrap_or("unknown")
        .to_string();
    let timeout = headers
        .get(HEADER_TIMEOUT_SECS)
        .and_then(|value| value.parse::<f64>().ok())
        .filter(|value| value.is_finite() && *value > 0.0)
        .unwrap_or(DEFAULT_WEBHOOK_TIMEOUT_SECS);
    let budget = (timeout - 0.5).max(0.2);
    let decision = request_approval(shared, &backend, request, budget);
    write_http_response(stream, 200, &decision.to_response());
    Ok(())
}

fn peer_credentials(stream: &UnixStream) -> Result<(i32, u32, u32), String> {
    let cred = socket_peercred(stream).map_err(|error| format!("getsockopt failed: {error}"))?;
    Ok((cred.pid.as_raw_pid(), cred.uid.as_raw(), cred.gid.as_raw()))
}

fn verify_peer(stream: &UnixStream, mode: PeerMode) -> Result<String, String> {
    if mode == PeerMode::None {
        return Ok("test-mode".to_string());
    }
    let (pid, uid, _gid) = peer_credentials(stream)?;
    let current_uid = fs::metadata("/proc/self")
        .map(|meta| meta.uid())
        .map_err(|error| format!("cannot read current uid: {error}"))?;
    if uid != current_uid {
        return Err(format!("uid {uid} != {current_uid}"));
    }
    let status = fs::read_to_string(format!("/proc/{pid}/status"))
        .map_err(|error| format!("cannot read peer {pid} status: {error}"))?;
    let ppid = status
        .lines()
        .find_map(|line| line.strip_prefix("PPid:"))
        .and_then(|value| value.trim().parse::<i32>().ok())
        .ok_or_else(|| format!("peer {pid} status has no PPid"))?;
    let comm = fs::read_to_string(format!("/proc/{ppid}/comm"))
        .map_err(|error| format!("cannot read parent {ppid} comm: {error}"))?
        .trim()
        .to_string();
    if comm != "nono" {
        return Err(format!("peer {pid} parent {ppid} is {comm:?}, not nono"));
    }
    let self_status = fs::read_to_string("/proc/self/status")
        .map_err(|error| format!("cannot read bridge status: {error}"))?;
    let wrapper_pid = self_status
        .lines()
        .find_map(|line| line.strip_prefix("PPid:"))
        .and_then(|value| value.trim().parse::<i32>().ok())
        .ok_or_else(|| "bridge status has no PPid".to_string())?;
    let nono_status = fs::read_to_string(format!("/proc/{ppid}/status"))
        .map_err(|error| format!("cannot read nono {ppid} status: {error}"))?;
    let nono_ppid = nono_status
        .lines()
        .find_map(|line| line.strip_prefix("PPid:"))
        .and_then(|value| value.trim().parse::<i32>().ok())
        .ok_or_else(|| format!("nono {ppid} status has no PPid"))?;
    if nono_ppid != wrapper_pid {
        return Err(format!(
            "peer {pid} belongs to nono {ppid} (parent {nono_ppid}), not this launcher {wrapper_pid}"
        ));
    }
    Ok(format!("pid={pid} parent={ppid}"))
}

fn handle_ui_line(shared: &Arc<Shared>, client_id: &str, line: &str) {
    let message: Value = match serde_json::from_str(line) {
        Ok(message) => message,
        Err(_) => {
            shared.logger.log("ignoring malformed TUI message");
            return;
        }
    };
    if message.get("type").and_then(Value::as_str) != Some("decision") {
        return;
    }
    let Some(request_id) = message.get("id").and_then(Value::as_str) else {
        return;
    };
    let Some(raw_decision) = message.get("decision").and_then(Value::as_str) else {
        return;
    };
    let decision = match raw_decision {
        "allow" => Decision::Granted,
        "allow_session" | "granted_session" | "always_allow" => Decision::GrantedForSession,
        "deny" => {
            let reason = message
                .get("reason")
                .and_then(Value::as_str)
                .unwrap_or("denied in dsh-tui");
            Decision::Denied(sanitize(reason, 200))
        }
        "deny_session" | "denied_session" | "always_deny" => Decision::DeniedForSession,
        _ => return,
    };
    if let Ok(state) = shared.state.lock() {
        state.handle_decision(client_id, request_id, decision);
    }
}

fn handle_ui(stream: UnixStream, shared: Arc<Shared>) {
    match verify_peer(&stream, shared.peer_mode) {
        Ok(peer) => {
            shared
                .logger
                .log(&format!("TUI approval client connected ({peer})"));
        }
        Err(reason) => {
            shared.logger.log(&format!("rejected TUI client: {reason}"));
            return;
        }
    }
    let writer = match stream.try_clone() {
        Ok(writer) => Arc::new(Mutex::new(writer)),
        Err(error) => {
            shared
                .logger
                .log(&format!("TUI client clone failed: {error}"));
            return;
        }
    };
    let client_id = next_id();
    if let Ok(mut state) = shared.state.lock() {
        state.register_client(client_id.clone(), Arc::clone(&writer));
    }
    shared.logger.log(&format!(
        "TUI approval client registered ({:.8})",
        client_id
    ));

    let mut reader = BufReader::new(stream);
    loop {
        match read_line_limited(&mut reader, MAX_UI_LINE_BYTES) {
            Ok(Some(line)) => {
                let text = String::from_utf8_lossy(&line);
                let trimmed = text.trim();
                if trimmed.is_empty() {
                    continue;
                }
                handle_ui_line(&shared, &client_id, trimmed);
            }
            Ok(None) => break,
            Err(error) => {
                shared
                    .logger
                    .log(&format!("TUI client read error: {error}"));
                break;
            }
        }
    }

    let pending = if let Ok(mut state) = shared.state.lock() {
        state.unregister_client(&client_id)
    } else {
        Vec::new()
    };
    for pending in pending {
        if let Ok(mut state) = pending.state.lock() {
            if !state.decided {
                state.decision = Some(Decision::Denied(
                    "TUI approval client disconnected".to_string(),
                ));
                state.decided = true;
                pending.changed.notify_all();
            }
        }
    }
    shared.logger.log(&format!(
        "TUI approval client disconnected ({:.8})",
        client_id
    ));
}

fn prepare_socket(path: &Path) -> Result<UnixListener, String> {
    if path.symlink_metadata().is_ok() {
        let meta = path
            .symlink_metadata()
            .map_err(|error| format!("stat {}: {error}", path.display()))?;
        if !meta.file_type().is_socket() {
            return Err(format!(
                "refusing to replace non-socket path: {}",
                path.display()
            ));
        }
        match UnixStream::connect(path) {
            Ok(_stream) => {
                return Err("approval bridge is already running".to_string());
            }
            Err(_) => {
                fs::remove_file(path).map_err(|error| format!("remove stale socket: {error}"))?;
            }
        }
    }
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|error| format!("create socket directory: {error}"))?;
    }
    let listener = UnixListener::bind(path)
        .map_err(|error| format!("bind unix socket {}: {error}", path.display()))?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))
        .map_err(|error| format!("chmod socket: {error}"))?;
    Ok(listener)
}

fn absolutize(path: PathBuf) -> Result<PathBuf, String> {
    if path.is_absolute() {
        Ok(path)
    } else {
        let cwd = env::current_dir().map_err(|error| format!("current dir: {error}"))?;
        Ok(cwd.join(path))
    }
}

struct Config {
    webhook_socket: PathBuf,
    ui_socket: PathBuf,
    log_file: Option<PathBuf>,
    peer_mode: PeerMode,
}

fn parse_args() -> Result<Config, String> {
    let mut webhook_socket: Option<PathBuf> = None;
    let mut ui_socket: Option<PathBuf> = None;
    let mut log_file: Option<PathBuf> = None;
    let mut peer_mode = PeerMode::Strict;
    let args: Vec<String> = env::args().skip(1).collect();
    let mut index = 0;
    while index < args.len() {
        let arg = &args[index];
        let mut take_value = |name: &str| -> Result<String, String> {
            index += 1;
            args.get(index)
                .cloned()
                .ok_or_else(|| format!("missing value for {name}"))
        };
        match arg.as_str() {
            "--webhook-socket" => {
                webhook_socket = Some(absolutize(PathBuf::from(take_value(arg)?))?);
            }
            "--ui-socket" => {
                ui_socket = Some(absolutize(PathBuf::from(take_value(arg)?))?);
            }
            "--log-file" => {
                let value = take_value(arg)?;
                log_file = if value.is_empty() {
                    None
                } else {
                    Some(absolutize(PathBuf::from(value))?)
                };
            }
            "--peer-mode" => {
                let value = take_value(arg)?;
                peer_mode = match value.as_str() {
                    "strict" => PeerMode::Strict,
                    "none" => PeerMode::None,
                    _ => return Err(format!("invalid peer mode: {value}")),
                };
            }
            "-h" | "--help" => {
                println!(
                    "Usage: nono-approval-bridge --webhook-socket PATH --ui-socket PATH [--log-file PATH] [--peer-mode strict|none]"
                );
                std::process::exit(0);
            }
            other => return Err(format!("unknown argument: {other}")),
        }
        index += 1;
    }
    let webhook_socket = webhook_socket.ok_or_else(|| "missing --webhook-socket".to_string())?;
    let ui_socket = ui_socket.ok_or_else(|| "missing --ui-socket".to_string())?;
    if webhook_socket == ui_socket {
        return Err("webhook and UI sockets must differ".to_string());
    }
    Ok(Config {
        webhook_socket,
        ui_socket,
        log_file,
        peer_mode,
    })
}

fn run() -> Result<(), String> {
    let config = parse_args()?;
    let logger = Arc::new(
        Logger::new(config.log_file.as_deref())
            .map_err(|error| format!("open log file: {error}"))?,
    );
    let shared = Arc::new(Shared {
        state: Mutex::new(BridgeState::new()),
        logger: Arc::clone(&logger),
        peer_mode: config.peer_mode,
    });

    let webhook_listener = prepare_socket(&config.webhook_socket)?;
    let ui_listener = match prepare_socket(&config.ui_socket) {
        Ok(listener) => listener,
        Err(error) => {
            let _ = fs::remove_file(&config.webhook_socket);
            return Err(error);
        }
    };
    logger.log(&format!(
        "[nono-approval-bridge] listening on webhook={} ui={}",
        config.webhook_socket.display(),
        config.ui_socket.display()
    ));

    {
        let shared = Arc::clone(&shared);
        thread::spawn(move || {
            for stream in webhook_listener.incoming() {
                match stream {
                    Ok(stream) => {
                        let shared = Arc::clone(&shared);
                        thread::spawn(move || handle_webhook(stream, shared));
                    }
                    Err(error) => {
                        shared.logger.log(&format!("webhook accept error: {error}"));
                    }
                }
            }
        });
    }
    {
        let shared = Arc::clone(&shared);
        thread::spawn(move || {
            for stream in ui_listener.incoming() {
                match stream {
                    Ok(stream) => {
                        let shared = Arc::clone(&shared);
                        thread::spawn(move || handle_ui(stream, shared));
                    }
                    Err(error) => {
                        shared.logger.log(&format!("UI accept error: {error}"));
                    }
                }
            }
        });
    }

    loop {
        thread::sleep(Duration::from_secs(3600));
    }
}

fn main() {
    if let Err(error) = run() {
        eprintln!("nono-approval-bridge: {error}");
        std::process::exit(1);
    }
}
