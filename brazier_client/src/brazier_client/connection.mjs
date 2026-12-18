// The rules of the client's connection lifecycle, as pure functions: its
// settings, how long to wait before the next try, and the state the page
// shows. brazier_client_ffi.mjs holds the socket, the timers and the DOM.

/**
 * The settings a page has when the server renders none. They are the ones of
 * `connection.default_config()` (src/brazier/connection.gleam), which says
 * what each means; a test compares the two.
 */
export const CONNECTION_DEFAULTS = Object.freeze({
  quiet_ms: 700,
  reconnect_first_ms: 500,
  reconnect_max_ms: 5000,
  connect_timeout_ms: 10000,
  heartbeat_ms: 15000,
  heartbeat_timeout_ms: 8000,
});

/**
 * The settings of `raw`, the app root's data-brazier-connection-config: JSON
 * with every setting of CONNECTION_DEFAULTS and no other. Null (no
 * attribute) is the defaults. Throws on anything else, since the server
 * checked the settings it rendered.
 */
export function parseConnectionConfig(raw) {
  if (raw === null) return CONNECTION_DEFAULTS;
  let value;
  try {
    value = JSON.parse(raw);
  } catch (e) {
    throw new Error("parseConnectionConfig: not JSON (" + e.message + "): " + raw);
  }
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new Error("parseConnectionConfig: not an object: " + raw);
  }
  const names = Object.keys(CONNECTION_DEFAULTS);
  for (const name of Object.keys(value)) {
    if (!names.includes(name)) throw new Error("parseConnectionConfig: unknown setting " + name);
  }
  for (const name of names) {
    const least = name === "quiet_ms" ? 0 : 1;
    if (!Number.isSafeInteger(value[name]) || value[name] < least) {
      throw new Error("parseConnectionConfig: " + name + " must be a whole number of at least " + least + ", got " + JSON.stringify(value[name]));
    }
  }
  if (value.reconnect_max_ms < value.reconnect_first_ms) {
    throw new Error("parseConnectionConfig: reconnect_max_ms is below reconnect_first_ms: " + raw);
  }
  return Object.freeze(value);
}

/**
 * How to pace the next try after a close with `code`: "quick" for a lost
 * network or a server going away (a deploy), which a try soon after mends,
 * and "paced" for a server that answered and refused (1008, 1011, 1013, 4xxx),
 * which quick tries would only load. A hidden tab has nobody waiting, so it
 * is always paced.
 */
export function reconnectPace(code, hidden) {
  if (!Number.isSafeInteger(code)) throw new Error("reconnectPace: the close code must be an integer, got " + code);
  if (hidden) return "paced";
  return code === 1000 || code === 1001 || code === 1005 || code === 1006 || code === 1012 ? "quick" : "paced";
}

/**
 * The delay before quick try number `attempts` (from 0): the first delay,
 * doubled each time up to the maximum, of which between a half and the whole
 * is waited, so the pages of a restarted server do not all return at once.
 */
export function quickReconnectDelayMs(attempts, random01, config) {
  if (!Number.isSafeInteger(attempts) || attempts < 0) {
    throw new Error("quickReconnectDelayMs: attempts must be a non-negative integer, got " + attempts);
  }
  if (typeof random01 !== "number" || !(random01 >= 0 && random01 < 1)) {
    throw new Error("quickReconnectDelayMs: random01 must be in [0, 1), got " + random01);
  }
  const whole = Math.min(config.reconnect_first_ms * Math.pow(2, Math.min(attempts, 30)), config.reconnect_max_ms);
  return Math.ceil(whole / 2 + random01 * (whole / 2));
}

/**
 * The connection state the page shows:
 *   error        - the client gave up: only loading the page again helps
 *   connected    - the server's model is applied
 *   offline      - away for longer than the quiet period, browser offline
 *   reconnecting - away for longer than the quiet period
 * and within the quiet period what it showed before (`shown`), so a short
 * loss is never seen. `connecting` is what a page shows first.
 */
export function connectionStateOf({ failed, synced, quietOver, online, shown }) {
  if (failed) return "error";
  if (synced) return "connected";
  if (quietOver) return online ? "reconnecting" : "offline";
  return shown;
}

/** Whether the shown state refuses what must not be sent late. */
export function isAway(state) {
  return state === "reconnecting" || state === "offline" || state === "error";
}
