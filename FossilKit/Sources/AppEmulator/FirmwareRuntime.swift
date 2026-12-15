import Foundation

/// JavaScript stand-ins for what the Hybrid HR firmware gives an app, written from the
/// Fossil-HR-SDK DOCUMENTATION.md ("Api functions", "State machine", "Events") and the SDK examples.
///
/// The firmware itself is closed, so this is a model, not a copy: anything the SDK doesn't document
/// (exact timer event fields, config-update events, rendering) is our best guess and is marked as such.
/// Native hooks are installed as `__hr.*` by `AppEmulator`.
enum FirmwareRuntime {
    static let script = #"""
    var __hr_response = null;

    // SDK "State machine": constructor(self, global_handler, state_handler, ?, initial_state).
    // Minified members used by apps: d(state) switches state, _(event, response) dispatches, n = current.
    function state_machine(self, global_handler, state_handler, unused, initial_state) {
        this.self = self;
        this.global_handler = global_handler;
        this.state_handler = state_handler;
        this.n = initial_state;
    }
    state_machine.prototype.d = function (next) {
        var response = __hr_response;
        if (this.n !== undefined) {
            var exit = this.state_handler(this.n, 'exit');
            if (typeof exit === 'function') exit(this.self, response);
        }
        __hr.stateChanged(String(this.n), String(next));
        this.n = next;
        var entry = this.state_handler(next, 'entry');
        if (typeof entry === 'function') entry(this.self, response);
    };
    state_machine.prototype._ = function (event, response) {
        __hr_response = response;
        if (typeof this.global_handler === 'function') this.global_handler(this.self, this, event, response);
        var during = this.state_handler(this.n, 'during');
        if (typeof during === 'function') during(this.self, this, event, response);
    };

    // SDK "Api functions".
    function req_data(node_name, query, timeout, flag) { __hr.request(String(node_name), String(query), timeout || 0); }
    function stop_req_timeout() {}
    function is_this_query_expired() { return false; }
    function start_timer(node_name, timer_id, ms) { __hr.startTimer(String(timer_id), ms || 0); }
    function stop_timer(node_name, timer_id) { __hr.stopTimer(String(timer_id)); }
    // Our timer_expired events carry `timer_name` (the real field name is undocumented; apps use this helper).
    function is_this_timer_expired(event, node_name, timer_name) {
        return event && event.type === 'timer_expired' && event.timer_name === timer_name;
    }
    function now() { return __hr.now(); }
    function get_unix_time() { return __hr.unixTime(); }
    function save_node_persist(node_name) { __hr.persist(); }
    // Returns the hand angles for the current time, as Gadgetbridge's open-source face reads them
    // (hands.hour_pos / hands.minute_pos), and turns on time_telling_update events (every 20 s there).
    function enable_time_telling() { return __hr.timeTelling(true); }
    function disable_time_telling() { __hr.timeTelling(false); }
    function get_common() { return common; }

    // printf-style formatting: %s %d %i %f %x %% with optional zero-pad/width/precision.
    function localization_snprintf(format) {
        var args = Array.prototype.slice.call(arguments, 1), i = 0;
        return String(format).replace(/%(0?)(\d*)(?:\.(\d+))?([sdifx%])/g, function (all, zero, width, prec, kind) {
            if (kind === '%') return '%';
            var v = args[i++], s;
            if (kind === 'd' || kind === 'i') s = String(Math.trunc ? Math.trunc(Number(v)) : (Number(v) | 0));
            else if (kind === 'f') s = Number(v).toFixed(prec === undefined ? 6 : Number(prec));
            else if (kind === 'x') s = (Number(v) >>> 0).toString(16);
            else s = String(v);
            var sign = (zero && s.charAt(0) === '-') ? '-' : '';
            if (sign) s = s.slice(1);
            while (width && sign.length + s.length < Number(width)) s = (zero ? '0' : ' ') + s;
            return sign + s;
        });
    }

    // Emulator only, not on the watch: every call is logged with a reminder.
    var console = { log: function () { __hr.consoleLog(Array.prototype.slice.call(arguments).map(String).join(' ')); } };
    function print() { console.log.apply(console, arguments); }
    """#
}
