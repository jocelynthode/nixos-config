import net from "node:net";
import os from "node:os";
import path from "node:path";

export const name = "nono-approval-bridge";
export const inject = ["tuiDialogs", "tuiStatus"];

const DEFAULT_SOCKET = path.join(
  os.homedir(),
  ".config",
  "nono",
  "approval-ui",
  "tui.sock",
);
const MAX_LINE_BYTES = 256 * 1024;
const TITLE_LIMIT = 110;
const DETAIL_LIMIT = 360;
const SESSION_SCOPED_KINDS = new Set(["network", "endpoint", "unix_socket"]);

function scalar(value) {
  if (typeof value === "string") return value;
  if (value === null || value === undefined) return "";
  if (typeof value === "number" || typeof value === "boolean")
    return String(value);
  return "";
}

function flatten(value) {
  return scalar(value)
    .replace(/[\x00-\x1f\x7f-\x9f]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

function clip(value, limit) {
  const text = flatten(value);
  const points = [...text];
  if (points.length <= limit) return text;
  return `${points.slice(0, limit - 1).join("")}\u2026`;
}

function field(label, value) {
  const text = flatten(value);
  return text ? `${label}: ${text}` : "";
}

function joinParts(parts) {
  return parts.filter((part) => part !== "").join(" \u00b7 ");
}

export function describeRequest(request) {
  const kind = flatten(request?.capability_type) || "unknown";
  const reason = field("reason", request?.reason);
  let title;
  let details;

  if (kind === "command") {
    const command = flatten(request?.command);
    const args = Array.isArray(request?.args)
      ? request.args.slice(1).map(flatten)
      : [];
    title = `nono command approval: ${command || "?"}${args.length > 0 ? ` ${args.join(" ")}` : ""}`;
    details = joinParts([
      field("command", command),
      args.length > 0 ? `args: ${args.join(" ")}` : "",
      reason,
      field("caller", request?.caller),
      field("rule", request?.intercept_rule),
    ]);
  } else if (kind === "network") {
    const host = flatten(request?.host);
    const port = flatten(request?.port);
    title = `nono network approval: ${host || "?"}${port ? `:${port}` : ""}`;
    details = joinParts([
      field("host", host),
      field("port", port),
      field("protocol", request?.protocol),
      reason,
    ]);
  } else if (kind === "endpoint") {
    const method = flatten(request?.method);
    const requestPath = flatten(request?.path);
    title = `nono endpoint approval: ${method || "?"} ${requestPath}`.trim();
    details = joinParts([
      field("method", method),
      field("path", requestPath),
      field("upstream", request?.upstream),
      field("route", request?.route_id),
      field("rule", request?.rule_label),
      field("operation", request?.operation),
      reason,
    ]);
  } else if (kind === "capability") {
    const capabilityPath = flatten(request?.path);
    title = `nono file approval: ${capabilityPath}`;
    details = joinParts([
      field("path", capabilityPath),
      field("access", request?.access),
      reason,
    ]);
  } else if (kind === "unix_socket") {
    const socketPath = flatten(request?.path);
    title = `nono socket approval: ${socketPath}`;
    details = joinParts([
      field("socket", socketPath),
      field("op", request?.op),
      reason,
    ]);
  } else {
    title = `nono ${kind} approval`;
    details = joinParts([
      field("request_id", request?.request_id),
      field("session_id", request?.session_id),
      reason,
    ]);
  }

  if (!details) details = "No request details were supplied by nono.";
  return {
    kind,
    title: clip(title, TITLE_LIMIT),
    message: clip(details, DETAIL_LIMIT),
  };
}

export function apply(ctx, config = {}) {
  const socketPath =
    typeof config?.socketPath === "string" && config.socketPath !== ""
      ? config.socketPath
      : DEFAULT_SOCKET;

  let stopped = false;
  let socket = null;
  let reconnectTimer = null;
  let warnedDisconnected = false;
  let uiReady = false;
  let presenting = false;
  let activeDetail = null;
  const queue = [];
  const pendingIds = new Set();
  const controllers = new Set();
  const detailListeners = new Set();

  const warn = (message) => {
    try {
      ctx.logger?.warn?.(`nono-approval: ${message}`);
    } catch {
      // Logging must never disturb the plugin lifecycle.
    }
  };

  const subscribeDetail = (listener) => {
    detailListeners.add(listener);
    return () => detailListeners.delete(listener);
  };

  const detailSnapshot = () => activeDetail;

  const setActiveDetail = (value) => {
    activeDetail = value;
    for (const listener of [...detailListeners]) {
      try {
        listener();
      } catch {
        // A subscriber failure must never drop an approval decision.
      }
    }
  };

  const send = (payload) => {
    if (socket === null || socket.destroyed || !socket.writable) return false;
    try {
      socket.write(`${JSON.stringify(payload)}\n`);
      return true;
    } catch {
      return false;
    }
  };

  const scheduleReconnect = () => {
    if (stopped || reconnectTimer !== null) return;
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      connect();
    }, 1000);
    reconnectTimer.unref?.();
  };

  const dropPending = () => {
    for (const controller of controllers) controller.abort();
    controllers.clear();
    queue.length = 0;
    pendingIds.clear();
    setActiveDetail(null);
  };

  const drainQueue = async () => {
    if (presenting) return;
    presenting = true;
    try {
      while (!stopped && queue.length > 0) {
        const item = queue.shift();
        if (!pendingIds.has(item.id)) continue;
        const controller = new AbortController();
        controllers.add(controller);
        setActiveDetail({ title: item.title, message: item.detail });
        const sessionScoped = SESSION_SCOPED_KINDS.has(item.kind);
        const options = sessionScoped
          ? [
              { id: "deny", label: "Deny once" },
              { id: "deny_session", label: "Deny for this session" },
              { id: "allow", label: "Allow once" },
              { id: "allow_session", label: "Allow for this session" },
            ]
          : [
              { id: "deny", label: "Deny" },
              { id: "allow", label: "Allow once" },
            ];
        let decision = "deny";
        try {
          const answer = await ctx.tuiDialogs.select({
            title: item.title,
            options,
            signal: controller.signal,
            timeoutMs: Math.max(
              200,
              Math.floor(item.timeoutBudget * 1000) - 200,
            ),
          });
          if (answer === "allow") decision = "allow";
          else if (answer === "allow_session") decision = "allow_session";
          else if (answer === "deny_session") decision = "deny_session";
        } catch (error) {
          warn(
            `approval dialog failed: ${error instanceof Error ? error.message : String(error)}`,
          );
        } finally {
          controllers.delete(controller);
        }
        setActiveDetail(null);
        const stillPending = pendingIds.delete(item.id);
        if (stillPending && !stopped) {
          send({
            type: "decision",
            id: item.id,
            decision,
            ...(decision === "deny" ? { reason: "denied in dsh-tui" } : {}),
          });
        }
      }
    } finally {
      presenting = false;
      if (!stopped && queue.length > 0) void drainQueue();
    }
  };

  const handleApproval = (message) => {
    const id = typeof message?.id === "string" ? message.id : "";
    if (!id) return;
    if (!uiReady) {
      send({
        type: "decision",
        id,
        decision: "deny",
        reason: "TUI screen is not ready",
      });
      return;
    }
    if (pendingIds.has(id)) return;
    const request = message?.request;
    if (
      request === null ||
      typeof request !== "object" ||
      Array.isArray(request)
    ) {
      send({
        type: "decision",
        id,
        decision: "deny",
        reason: "malformed nono request",
      });
      return;
    }
    const timeoutSecs = Number(message?.timeout_secs);
    const timeoutBudget =
      Number.isFinite(timeoutSecs) && timeoutSecs > 0 ? timeoutSecs : 60;
    const { kind, title, message: detail } = describeRequest(request);
    pendingIds.add(id);
    queue.push({ id, kind, title, detail, timeoutBudget });
    void drainQueue();
  };

  const handleLine = (line) => {
    if (line.trim() === "") return;
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      return;
    }
    if (message?.type === "approval") {
      handleApproval(message);
    }
  };

  const connect = () => {
    if (stopped) return;
    const current = net.createConnection(socketPath);
    socket = current;
    let buffer = "";
    current.setEncoding("utf8");
    current.on("connect", () => {
      warnedDisconnected = false;
      current.write(`${JSON.stringify({ type: "register", version: 1 })}\n`);
    });
    current.on("data", (chunk) => {
      buffer += chunk;
      if (Buffer.byteLength(buffer) > MAX_LINE_BYTES) {
        current.destroy();
        return;
      }
      let newline = buffer.indexOf("\n");
      while (newline !== -1) {
        const line = buffer.slice(0, newline);
        buffer = buffer.slice(newline + 1);
        handleLine(line);
        newline = buffer.indexOf("\n");
      }
    });
    current.on("error", (error) => {
      if (!warnedDisconnected && !stopped) {
        warnedDisconnected = true;
        warn(
          `approval bridge unavailable at ${socketPath}: ${error.code ?? error.message}`,
        );
      }
    });
    current.on("close", () => {
      if (socket === current) {
        socket = null;
        dropPending();
        scheduleReconnect();
      }
    });
  };

  ctx.effect(() => {
    const ApprovalStatusView = ({ React, ui }) => {
      const detail = React.useSyncExternalStore(
        subscribeDetail,
        detailSnapshot,
        detailSnapshot,
      );
      React.useEffect(() => {
        uiReady = true;
      }, []);
      if (!detail) return null;
      return React.createElement(
        ui.Box,
        { flexDirection: "column" },
        React.createElement(ui.Text, { dimColor: true }, detail.message),
      );
    };
    let disposeView = null;
    try {
      disposeView = ctx.tuiStatus.registerView({
        key: "nono-approval-bridge:status",
        maxRows: 3,
        component: ApprovalStatusView,
      });
      if (typeof disposeView !== "function") {
        warn("TUI status view was refused; approvals will be denied");
        disposeView = null;
      }
    } catch (error) {
      warn(
        `TUI status view registration failed: ${error instanceof Error ? error.message : String(error)}`,
      );
    }
    connect();
    return () => {
      stopped = true;
      if (reconnectTimer !== null) clearTimeout(reconnectTimer);
      reconnectTimer = null;
      dropPending();
      if (typeof disposeView === "function") disposeView();
      if (socket !== null) {
        socket.destroy();
        socket = null;
      }
    };
  }, "nono-approval bridge client");
}
