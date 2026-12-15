// World Clock — while open, the watch's physical hands show the time in another time zone.
// top / bottom: previous / next zone · middle: keep this zone as the default · middle hold: exit.
//
// Zone offsets are fixed minutes from UTC. The phone can replace the list (with today's DST-correct
// offsets) by pushing config: {"push":{"set":{"worldclockApp._.config.zones":[["Tokyo",540],…]}}}
return {
    node_name: '',
    manifest: { timers: ['tick'] },
    persist: { version: 1, data: ['zone_index'] },
    config: {},
    zone_index: 0,
    zones: [['UTC', 0], ['London', 0], ['New York', -300], ['Chicago', -360], ['San Francisco', -480],
            ['Berlin', 60], ['India', 330], ['Tokyo', 540], ['Sydney', 660]],

    handler: function (event, response) {
        this.wrap_event(event)
        this.wrap_response(response)
        this.state_machine.handle_event(event, response)
    },

    // Time in the selected zone as {h, m}.
    zone_time: function () {
        var offset = this.zones[this.zone_index][1]
        var minutes = Math.floor((get_unix_time() + offset * 60) / 60) % 1440
        if (minutes < 0) minutes += 1440
        return { h: Math.floor(minutes / 60), m: minutes % 60 }
    },
    offset_label: function (offset) {
        var sign = offset < 0 ? '-' : '+'
        var abs = Math.abs(offset)
        var mins = abs % 60
        return 'UTC' + sign + Math.floor(abs / 60) + (mins ? ':' + (mins < 10 ? '0' : '') + mins : '')
    },
    show: function (response) {
        var t = this.zone_time()
        // Hand angles in degrees clockwise from 12.
        response.move_hands(Math.round((t.h % 12) * 30 + t.m / 2), t.m * 6, false)
        var zone = this.zones[this.zone_index]
        response.draw_screen(this.node_name, true, {
            json_file: 'clock_layout',
            title: zone[0],
            time: localization_snprintf('%02d:%02d', t.h, t.m),
            detail: localization_snprintf('%s  %d/%d', this.offset_label(zone[1]), this.zone_index + 1, this.zones.length)
        })
    },
    apply_config: function () {
        var zones = this.config.zones
        if (zones && zones.length) {
            this.zones = zones
            if (this.zone_index >= zones.length) this.zone_index = 0
        }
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
            state_machine.d('clock')
        } else if (event.type === 'system_state_update' && event.concerns_this_app === true && event.new_state !== 'visible') {
            stop_timer(self.node_name, 'tick')
            state_machine.d('background')
        } else if (event.type === 'middle_hold') {
            stop_timer(self.node_name, 'tick')
            response.go_home(true)
        } else if (event.type === 'node_config_update') {
            self.apply_config()
        }
    },
    handle_state_specific_event: function (state, phase) {
        if (state === 'clock' && phase === 'entry') {
            return function (self, response) {
                self.apply_config()
                self.show(response)
                start_timer(self.node_name, 'tick', 30000)
            }
        }
        if (state === 'clock' && phase === 'during') {
            return function (self, state_machine, event, response) {
                var n = self.zones.length
                if (event.type === 'top_short_press_release') {
                    self.zone_index = (self.zone_index + n - 1) % n
                } else if (event.type === 'bottom_short_press_release') {
                    self.zone_index = (self.zone_index + 1) % n
                } else if (event.type === 'middle_short_press_release') {
                    save_node_persist(self.node_name)
                } else if (event.type === 'timer_expired' && is_this_timer_expired(event, self.node_name, 'tick')) {
                    start_timer(self.node_name, 'tick', 30000)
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
