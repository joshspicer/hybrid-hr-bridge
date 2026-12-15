// Shortcut — one watch button runs one iPhone Shortcut.
// The iPhone app installs a renamed copy of this app per button (shortcut1App … shortcut6App), so
// node_name says which button it is. Opening the app is the trigger: it asks the phone right away.
//
// Watch → phone: req_data(... '"type": "shortcut_run", "app": "<node_name>"' ...)
// Phone → watch: {"res":{"id":N,"set":{"<node>._.config.status":"…"}}} (the commuteApp reply pattern
// Gadgetbridge uses), and {"push":{"set":{"<node>._.config.label":"Lights off"}}} when you pick a shortcut.
// middle: run again · middle hold: exit · closes itself a few seconds after the phone answers.
return {
    node_name: '',
    manifest: { timers: ['request_timeout', 'close'] },
    persist: { version: 1, data: ['label'] },
    config: {},
    label: '',
    status: '',
    last_status: '',
    awaiting: false,

    handler: function (event, response) {
        this.wrap_event(event)
        this.wrap_response(response)
        this.state_machine.handle_event(event, response)
    },

    run: function () {
        stop_timer(this.node_name, 'close')
        if (!this.label) {
            this.status = 'No shortcut yet. Pick one in the iPhone app: Buttons.'
            start_timer(this.node_name, 'close', 8000)
            return
        }
        this.awaiting = true
        this.status = 'Sending to iPhone...'
        // The request carries only what's sent here, so name the copy (= the button) too.
        req_data(this.node_name, '"type": "shortcut_run", "app": "' + this.node_name + '"', 15000, true)
        start_timer(this.node_name, 'request_timeout', 15000)
    },
    finish: function (text) {
        this.awaiting = false
        this.status = text
        stop_timer(this.node_name, 'request_timeout')
        start_timer(this.node_name, 'close', 6000)
    },
    apply_config: function () {
        var c = this.config
        if (c.label !== undefined && c.label !== this.label) {
            this.label = c.label
            save_node_persist(this.node_name)
        }
        // A config update carries every key, so only a new status (or one we're waiting for) counts.
        if (c.status && (this.awaiting || c.status !== this.last_status)) {
            this.last_status = c.status
            this.finish(c.status)
        }
    },
    show: function (response) {
        response.draw_screen(this.node_name, true, {
            json_file: 'shortcut_layout',
            title: this.label || 'Shortcut',
            text: this.status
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
            state_machine.d('shortcut')
        } else if (event.type === 'middle_hold') {
            response.go_home(true)
        } else if (event.type === 'node_config_update' && state_machine.n !== 'shortcut') {
            self.apply_config() // label pushed while closed
        }
    },
    handle_state_specific_event: function (state, phase) {
        if (state === 'shortcut' && phase === 'entry') {
            return function (self, response) {
                response.move_hands(180, 180, false) // both hands at 6, under the text
                if (self.config.label) self.label = self.config.label
                self.last_status = self.config.status || ''
                self.run()
                self.show(response)
            }
        }
        if (state === 'shortcut' && phase === 'during') {
            return function (self, state_machine, event, response) {
                if (event.type === 'middle_short_press_release') {
                    self.run()
                } else if (event.type === 'node_config_update') {
                    self.apply_config()
                } else if (event.type === 'timer_expired' && is_this_timer_expired(event, self.node_name, 'request_timeout')) {
                    self.finish("iPhone didn't answer. Is it nearby?")
                } else if (event.type === 'timer_expired' && is_this_timer_expired(event, self.node_name, 'close')) {
                    response.go_home(true)
                    return
                } else {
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
