// Glance — a page of text from the phone: next calendar event, next alarm, steps…
// middle: ask the phone for fresh text · top/bottom: previous/next line · middle hold: exit.
//
// Watch → phone: req_data(... '"type": "glance_refresh"' ...). The iPhone app answers with
// {"res":{"id":N,"set":{"glanceApp._.config.lines":[…]}}} (the pattern Gadgetbridge uses for commuteApp).
// Anything can also push lines: hrtool json '{"push":{"set":{"glanceApp._.config.lines":["Hello"]}}}'
return {
    node_name: '',
    manifest: { timers: ['request_timeout'] },
    persist: { version: 1, data: ['lines'] },
    config: {},
    lines: [],
    line_index: 0,
    waiting: false,

    handler: function (event, response) {
        this.wrap_event(event)
        this.wrap_response(response)
        this.state_machine.handle_event(event, response)
    },

    refresh: function () {
        this.waiting = true
        req_data(this.node_name, '"type": "glance_refresh"', 15000, true)
        start_timer(this.node_name, 'request_timeout', 15000)
    },
    apply_config: function () {
        var lines = this.config.lines
        if (lines && lines.length) {
            this.lines = lines
            this.line_index = 0
            this.waiting = false
            stop_timer(this.node_name, 'request_timeout')
            save_node_persist(this.node_name)
        }
    },
    show: function (response) {
        var text, footer
        if (this.lines.length === 0) {
            text = this.waiting ? 'Asking your phone...' : 'Nothing yet. Press the middle button.'
            footer = ''
        } else {
            text = this.lines[this.line_index]
            footer = localization_snprintf('%d/%d%s', this.line_index + 1, this.lines.length, this.waiting ? ' - updating' : '')
        }
        response.draw_screen(this.node_name, true, {
            json_file: 'glance_layout',
            text: text,
            footer: footer
        })
    },

    wrap_state_machine: function (sm) {
        sm.set_current_state = sm.d
        sm.handle_event = sm._
        sm.get_current_state = function () { return sm.n }
        return sm
    },
    wrap_event: function (e) {
        if (e.type === 'system_state_update') {
            e.concerns_this_app = e.de
            e.old_state = e.ze
            e.new_state = e.le
        }
        return e
    },
    wrap_response: function (response) {
        response.move_hands = function (hour, minute, relative) {
            response.move = { h: hour, m: minute, is_relative: relative }
        }
        response.go_home = function (kill_app) {
            response.action = { type: 'go_home', Se: kill_app }
        }
        response.draw_screen = function (node_name, full_update, layout_info) {
            response.draw = { update_type: full_update ? 'du4' : 'gu4' }
            response.draw[node_name] = { layout_function: 'layout_parser_json', layout_info: layout_info }
        }
        return response
    },

    handle_global_event: function (self, state_machine, event, response) {
        if (event.type === 'system_state_update' && event.concerns_this_app === true && event.new_state === 'visible') {
            state_machine.d('glance')
        } else if (event.type === 'middle_hold') {
            response.go_home(true)
        } else if (event.type === 'node_config_update') {
            self.apply_config()
        }
    },
    handle_state_specific_event: function (state, phase) {
        if (state === 'glance' && phase === 'entry') {
            return function (self, response) {
                response.move_hands(180, 180, false) // park both hands at 6: the text sits in the top half, the footer right of them
                self.refresh() // always ask on open; show the saved lines meanwhile
                self.show(response)
            }
        }
        if (state === 'glance' && phase === 'during') {
            return function (self, state_machine, event, response) {
                var n = self.lines.length
                if (event.type === 'middle_short_press_release') {
                    self.refresh()
                } else if (event.type === 'top_short_press_release' && n) {
                    self.line_index = (self.line_index + n - 1) % n
                } else if (event.type === 'bottom_short_press_release' && n) {
                    self.line_index = (self.line_index + 1) % n
                } else if (event.type === 'timer_expired' && is_this_timer_expired(event, self.node_name, 'request_timeout')) {
                    self.waiting = false
                } else if (event.type !== 'node_config_update') {
                    return
                }
                self.show(response)
            }
        }
    },
    init: function () {
        this.state_machine = new state_machine(this, this.handle_global_event,
            this.handle_state_specific_event, undefined, 'background')
        this.wrap_state_machine(this.state_machine)
    }
}
