// At a Glance — a watchface: date, the hour in UTC, your next calendar event, and a row of status icons.
//
// The watch keeps time itself (hands via enable_time_telling, date and UTC hour from get_unix_time), so
// the face redraws only when something changes: at the top of each hour, at local midnight, when the
// phone pushes new data, or when the phone connects or disconnects. E-ink only uses power to change.
//
// Phone → watch: {"push":{"set":{"customWatchFace._.config.<key>": …}}} (the namespace Gadgetbridge's
// face uses; see HybridHRWatchfaceFactory and its start_app push). Keys:
//   utc_offset  local offset from UTC in minutes, for the date
//   events      the next few calendar events, in Gadgetbridge's calendar format (onSendCalendar:
//               {"title", "start", "end", …}, start/end in unix seconds), soonest first. The face shows
//               the first that hasn't started and moves on by itself when it starts, so it stays right
//               even if the phone doesn't wake up for hours.
//   hour24      true for 14:30, false for 2:30 (the phone's setting)
//   icons       ["alarm", "focus", "rain", "phone_low"]: shown in that order; unknown names are skipped,
//               so a newer phone app can't break an older face. The watch adds "no_phone" itself.
//   start_app   open an app (kept from Gadgetbridge's face, so the iPhone app's "open on watch" works)
return {
    node_name: '',
    manifest: { timers: ['tick'] },
    persist: { version: 1, data: [] },
    config: {},
    last_drawn: '',
    last_hour: -1,
    icon_images: { alarm: 'icAlarm', focus: 'icFocus', rain: 'icRain', phone_low: 'icPhoneLow', no_phone: 'icNoPhone' },
    days: ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'],
    months: ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'],

    handler: function (event, response) {
        this.wrap_event(event)
        this.wrap_response(response)
        this.state_machine.handle_event(event, response)
    },

    offset_seconds: function () { return (Number(this.config.utc_offset) || 0) * 60 },
    // Days since 1970-01-01 → "MON 14 DEC" (civil_from_days, H. Hinnant).
    date_text: function () {
        var days = Math.floor((get_unix_time() + this.offset_seconds()) / 86400)
        var z = days + 719468
        var era = Math.floor(z / 146097)
        var doe = z - era * 146097
        var yoe = Math.floor((doe - Math.floor(doe / 1460) + Math.floor(doe / 36524) - Math.floor(doe / 146096)) / 365)
        var doy = doe - (365 * yoe + Math.floor(yoe / 4) - Math.floor(yoe / 100))
        var mp = Math.floor((5 * doy + 2) / 153)
        var day = doy - Math.floor((153 * mp + 2) / 5) + 1
        var month = mp < 10 ? mp + 3 : mp - 9
        var weekday = ((days % 7) + 11) % 7 // 1970-01-01 was a Thursday
        return this.days[weekday] + ' ' + day + ' ' + this.months[month - 1]
    },
    next_event: function () {
        var now = get_unix_time()
        var list = this.config.events || []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].start > now) return list[i]
        }
        return undefined
    },
    next_event_text: function () {
        var e = this.next_event()
        if (!e) return ''
        var minutes = Math.floor((e.start + this.offset_seconds()) / 60) % 1440
        var h = Math.floor(minutes / 60)
        var m = minutes % 60
        if (this.config.hour24 === false) h = (h + 11) % 12 + 1
        var text = localization_snprintf(this.config.hour24 === false ? '%d:%02d ' : '%02d:%02d ', h, m) + (e.title || 'Event')
        return text.length > 40 ? text.substring(0, 37) + '...' : text // two lines of the event font
    },
    utc_hour: function () { return Math.floor(get_unix_time() / 3600) % 24 },
    icons: function () {
        var out = []
        var names = this.config.icons || []
        for (var i = 0; i < names.length; i++) {
            if (this.icon_images[names[i]]) out.push(this.icon_images[names[i]])
        }
        if (get_common().app_status !== 'connected') out.push(this.icon_images.no_phone)
        return out.slice(0, 5)
    },
    // Wakes at the next UTC hour, local midnight or event start, whichever comes first.
    schedule_tick: function () {
        var now = get_unix_time()
        var wait = Math.min(3600 - now % 3600, 86400 - ((now + this.offset_seconds()) % 86400 + 86400) % 86400)
        var e = this.next_event()
        if (e) wait = Math.min(wait, e.start - now)
        stop_timer(this.node_name, 'tick')
        start_timer(this.node_name, 'tick', (wait + 1) * 1000)
    },
    draw: function (response, force) {
        var icons = this.icons()
        var info = {
            json_file: 'face_' + icons.length,
            date: this.date_text(),
            utc: localization_snprintf('UTC %02d', this.utc_hour()),
            event: this.next_event_text()
        }
        for (var i = 0; i < icons.length; i++) info['ic' + i] = icons[i]
        var key = JSON.stringify(info)
        if (!force && key === this.last_drawn) return // nothing changed: leave the e-ink alone
        // A full refresh once an hour clears e-ink ghosting; otherwise a quick partial one.
        var full = force || this.utc_hour() !== this.last_hour
        this.last_drawn = key
        this.last_hour = this.utc_hour()
        response.draw = { update_type: full ? 'gc4' : 'du4' }
        response.draw[this.node_name] = { layout_function: 'layout_parser_json', layout_info: info }
    },
    tell_time: function (response) {
        var hands = enable_time_telling()
        response.move_hands(hands.hour_pos, hands.minute_pos, false)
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
        response.open_app = function (name) {
            response.action = { type: 'open_app', node_name: name, class: 'watch_app' }
        }
        return response
    },

    handle_global_event: function (self, state_machine, event, response) {
        if (event.type === 'system_state_update' && event.concerns_this_app === true) {
            state_machine.d(event.new_state === 'visible' ? 'face' : 'background')
        } else if (event.type === 'node_config_update' && self.config.start_app !== undefined) {
            var app = self.config.start_app
            self.config.start_app = undefined
            response.open_app(app)
        }
    },
    handle_state_specific_event: function (state, phase) {
        if (state === 'face' && phase === 'entry') {
            return function (self, response) {
                self.tell_time(response)
                self.draw(response, true)
                self.schedule_tick()
            }
        }
        if (state === 'face' && phase === 'during') {
            return function (self, state_machine, event, response) {
                if (event.type === 'time_telling_update') {
                    self.tell_time(response) // every 20 s; no redraw
                } else if (event.type === 'timer_expired' && is_this_timer_expired(event, self.node_name, 'tick')) {
                    self.draw(response, false)
                    self.schedule_tick()
                } else if (event.type === 'node_config_update' || event.type === 'common_update') {
                    self.draw(response, false) // redraws only if what's shown changed
                    if (event.type === 'node_config_update') self.schedule_tick() // new events may start sooner
                }
            }
        }
        if (state === 'face' && phase === 'exit') {
            return function (self, response) {
                disable_time_telling()
                stop_timer(self.node_name, 'tick')
            }
        }
    },
    init: function () {
        this.state_machine = new state_machine(this, this.handle_global_event,
            this.handle_state_specific_event, undefined, 'background')
        this.wrap_state_machine(this.state_machine)
    }
}
