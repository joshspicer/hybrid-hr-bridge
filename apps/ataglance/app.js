// At a Glance — a watchface: pills for the date, UTC hour and an airport's flight conditions, a card for your next
// calendar event, and a row of status icons.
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
    manifest: { timers: ['tick', 'hands'] },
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
        try {
            this.state_machine.handle_event(event, response)
        } catch (e) {
            // The watch shows nothing when a face throws; tell the phone so it lands in the logs.
            var msg = String(e && e.message ? e.message : e).split('"').join("'").substring(0, 120)
            req_data(this.node_name, '"type": "face_error", "event": "' + event.type + '", "error": "' + msg + '"', 5000, true)
        }
    },

    offset_seconds: function () { return (Number(this.config.utc_offset) || 0) * 60 },
    // Days since 1970-01-01 → { weekday: "MON", day: "14", month: "DEC" } (civil_from_days, H. Hinnant).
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
        return { weekday: this.days[weekday], day: String(day), month: this.months[month - 1] }
    },
    next_event: function () {
        var now = get_unix_time()
        var list = this.config.events || []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].start > now) return list[i]
        }
        return undefined
    },
    // The next event as a "when" line ("13:30 in 4h" today, "TUE 13:30" on a later day) and its title
    // on one line, cut at a word boundary if it's longer. shown: false = no card.
    next_event_lines: function () {
        var e = this.next_event()
        if (!e) return { shown: false, when: ' ', title: ' ' }
        var local = e.start + this.offset_seconds()
        var minutes = Math.floor(local / 60) % 1440
        var h = Math.floor(minutes / 60)
        var m = minutes % 60
        if (this.config.hour24 === false) h = (h + 11) % 12 + 1
        var day = Math.floor(local / 86400)
        var today = Math.floor((get_unix_time() + this.offset_seconds()) / 86400)
        var time = localization_snprintf(this.config.hour24 === false ? '%d:%02d' : '%02d:%02d', h, m)
        var when = day === today ? time + ' in ' + this.countdown(e.start - get_unix_time())
            : this.days[((day % 7) + 11) % 7] + ' ' + time
        return { shown: true, when: when, title: this.clip(e.title || 'Event', this.title_chars) }
    },
    // Coarse on purpose, so the e-ink redraws rarely: whole hours (rounded up), then 10-minute steps in
    // the last hour. countdown_change says how many seconds until the text changes.
    countdown: function (seconds) {
        var minutes = Math.max(10, Math.ceil(seconds / 600) * 10)
        return seconds > 3600 ? Math.ceil(seconds / 3600) + 'h' : minutes >= 60 ? '1h' : minutes + 'm'
    },
    countdown_change: function (seconds) {
        var step = seconds > 3600 ? 3600 : 600
        return seconds - (Math.ceil(seconds / step) - 1) * step
    },
    title_chars: 20, // at ppem 14 inside the card
    // The text if it fits, else as many whole words as fit: a clean cut reads better on the small card
    // than a trailing "..." (the watch font has no '…'). Mid-word only if the first word alone is too long.
    clip: function (text, width) {
        if (text.length <= width) return text
        var cut = text.substring(0, width)
        var space = text.charAt(width) === ' ' ? cut.length : cut.lastIndexOf(' ')
        return space > 0 ? cut.substring(0, space) : cut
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
    // Airport weather from the phone: { apt: "KPAE", cat: "IFR", obs: unix seconds, wind: "16014G21",
    // xw: "16R X5G7" (best runway, crosswind kt) }. METARs come hourly;
    // one older than 55 minutes shows "-" (out of date), decided by the face itself, so a lost phone can't
    // leave it looking current. The phone fetches a few minutes after each new report is due.
    wx_max_age: 3300,
    wx_stale_at: function () {
        var wx = this.config.wx
        return wx && wx.obs ? Number(wx.obs) + this.wx_max_age : 0
    },
    // Texts for both designs: the joined pill (cat · xw, or mid alone when there's nothing to split)
    // and the split one (cat2 and xw2 pills). frame: which joined-pill frame to show.
    wx_lines: function () {
        var wx = this.config.wx
        if (!wx || !wx.apt) return { shown: false, frame: 'icPillWx0_4', cat: ' ', xw: ' ', mid: ' ', cat2: ' ', xw2: ' ' }
        if (!wx.cat) return { shown: true, frame: 'icPillWx_4', cat: ' ', xw: ' ', mid: 'NO DATA', cat2: '--', xw2: 'NO DATA' }
        if (!wx.obs || get_unix_time() >= this.wx_stale_at()) return { shown: true, frame: 'icPillWx_4', cat: ' ', xw: ' ', mid: '-', cat2: '-', xw2: '-' }
        // The runway part: best runway and crosswind, else the wind itself (variable or calm: no runway).
        var cat = String(wx.cat), xw = String(wx.xw || wx.wind || ' ')
        return { shown: true, frame: 'icPillWx_4', cat: cat, xw: xw, mid: ' ', cat2: cat, xw2: xw }
    },
    schedule_tick: function () {
        var now = get_unix_time()
        var wait = Math.min(3600 - now % 3600, 86400 - ((now + this.offset_seconds()) % 86400 + 86400) % 86400)
        var e = this.next_event()
        if (e) wait = Math.min(wait, e.start - now, this.countdown_change(e.start - now))
        var stale = this.wx_stale_at()
        if (stale > now) wait = Math.min(wait, stale - now)
        stop_timer(this.node_name, 'tick')
        start_timer(this.node_name, 'tick', (wait + 1) * 1000)
    },
    draw: function (response, force) {
        var icons = this.icons()
        var lines = this.next_event_lines()
        var date = this.date_text()
        var wx = this.wx_lines()
        var info = {
            json_file: 'face_' + icons.length,
            date: date.weekday + ' ' + date.day,
            utc: localization_snprintf('%02dZ', this.utc_hour()),
            // Each design (art/layouts.py VARIANTS) shows the keys it has nodes for and ignores the rest.
            cat: wx.cat,
            xw: wx.xw,
            wx_mid: wx.mid,
            cat2: wx.cat2,
            xw2: wx.xw2,
            when: lines.when,
            title: lines.title,
            // Frames to hide get a transparent image of the same size (art/layouts.py BLANKS).
            f_wx: wx.frame,
            f_cat: wx.shown ? 'icPillCat_3' : 'icPillCat0_3',
            f_xw: wx.shown ? 'icPillXw_3' : 'icPillXw0_3',
            f_card: lines.shown ? 'icCard_3' : 'icCard0_3'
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
    // A wrist flick: spin the hands once round (as Gadgetbridge's open-source face does, so you can see it
    // took), redraw everything (a full refresh also clears e-ink ghosting) and ask the phone for fresh data,
    // at most once a minute. The phone answers with the whole face config (AppModel+AppRequests.swift).
    refresh: function (response) {
        var now = get_unix_time()
        disable_time_telling()
        this.spin_until = now + 3
        response.move_hands(360, -360, true)
        stop_timer(this.node_name, 'hands')
        start_timer(this.node_name, 'hands', 2200)
        this.draw(response, true)
        if (!(now - this.last_refresh < 60)) {
            this.last_refresh = now
            req_data(this.node_name, '"type": "face_refresh"', 30000, true)
        }
    },
    // With a custom face showing, the watch hands button presses to the face, which opens the app
    // assigned to that button itself (as Gadgetbridge's open-source face does with button_assignments:
    // [{ button_evt: "bottom_short_press_release", name: "shortcut5App" }, …], sent by the phone).
    open_assigned: function (event, response) {
        var list = this.config.button_assignments || []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].button_evt === event.type) {
                response.open_app(list[i].name)
                return true
            }
        }
        return false
    },
    spinning: function () { return this.spin_until > get_unix_time() },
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
                if (self.open_assigned(event, response)) {
                    // a button with an app on it (Watch ▸ Buttons in the iPhone app)
                } else if (event.type === 'flick_away') {
                    self.refresh(response)
                } else if (event.type === 'timer_expired' && is_this_timer_expired(event, self.node_name, 'hands')) {
                    self.tell_time(response) // the flick's spin is over: back to the time
                } else if (event.type === 'time_telling_update') {
                    if (!self.spinning()) self.tell_time(response) // every 20 s; no redraw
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
                stop_timer(self.node_name, 'hands')
            }
        }
    },
    init: function () {
        this.state_machine = new state_machine(this, this.handle_global_event,
            this.handle_state_specific_event, undefined, 'background')
        this.wrap_state_machine(this.state_machine)
    }
}
