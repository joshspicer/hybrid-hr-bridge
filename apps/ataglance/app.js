// At a Glance — a watchface: pills for the date, UTC hour and an airport's flight conditions, a card for
// your next calendar event, and a row of status icons. Each design (art/layouts.py) is its own app built
// from this file; a design shows the info keys its layout has and ignores the rest.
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
//   icons       ["alarm", "focus", "phone_low"]: shown in that order; unknown names are skipped,
//               so a newer phone app can't break an older face. The watch adds "no_phone" itself.
//   wx          airport weather: { apt: "KPAE", cat: "IFR", obs: unix seconds, wind: "16014G21",
//               ceil: "OVC008" (or the visibility, "2SM", when that's what makes it IFR; "" for none),
//               xw: "16R X5G7" (best runway and crosswind), poll: seconds between asks for new weather }
//   local       local weather beside the hub: { temp: "46°", rain: unix seconds rain starts (0: none in the
//               next 12 hours), dry: unix seconds it stops (0: not in the forecast) }
//   tz2         second time zone for the hour pill: { label: "LON", offset: seconds east of UTC, until:
//               unix seconds of its next offset change, next: the offset after it }, so the face stays right
//               across a DST change without the phone. None, or label "Z": UTC ("14Z").
//   button_assignments  [{ button_evt: "bottom_short_press_release", name: "shortcut5App" }, …]. Two names
//               are actions of this face instead of apps: faceRefresh (as a wrist flick) and faceZone (the
//               hands show the second time zone for a few seconds).
//   start_app   open an app (kept from Gadgetbridge's face, so the iPhone app's "open on watch" works)
return {
    node_name: '',
    manifest: { timers: ['tick', 'hands'] },
    persist: { version: 1, data: [] },
    config: {},
    last_drawn: '',
    last_hour: -1,
    icon_images: { alarm: 'icAlarm', focus: 'icFocus', phone_low: 'icPhoneLow', no_phone: 'icNoPhone' },
    days: ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'],
    // Frames app.js can hide by naming the blank image of the same size (art/layouts.py HIDEABLE).
    frames: { wx: '150x24', rain: '84x24', temp: '56x24', card: '172x44' },
    frame: function (kind, size, shown) { return (shown ? kind : 'blank') + size },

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
    // "MON 14": the local weekday and day of the month (civil_from_days, H. Hinnant).
    date_text: function () {
        var days = Math.floor((get_unix_time() + this.offset_seconds()) / 86400)
        var z = days + 719468
        var era = Math.floor(z / 146097)
        var doe = z - era * 146097
        var yoe = Math.floor((doe - Math.floor(doe / 1460) + Math.floor(doe / 36524) - Math.floor(doe / 146096)) / 365)
        var doy = doe - (365 * yoe + Math.floor(yoe / 4) - Math.floor(yoe / 100))
        var mp = Math.floor((5 * doy + 2) / 153)
        var day = doy - Math.floor((153 * mp + 2) / 5) + 1
        return this.weekday(days) + ' ' + day
    },
    weekday: function (days) { return this.days[((days % 7) + 11) % 7] }, // 1970-01-01 was a Thursday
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
        var day = Math.floor((e.start + this.offset_seconds()) / 86400)
        var today = Math.floor((get_unix_time() + this.offset_seconds()) / 86400)
        var time = this.clock_text(e.start)
        var when = day === today ? time + ' in ' + this.countdown(e.start - get_unix_time())
            : this.weekday(day) + ' ' + time
        return { shown: true, when: when, title: this.clip(e.title || 'Event', this.title_chars) }
    },
    // "14:30", or "2:30" with hour24 off: the local time of unix seconds t.
    clock_text: function (t) {
        var minutes = Math.floor((t + this.offset_seconds()) / 60) % 1440
        var h = Math.floor(minutes / 60), m = minutes % 60
        if (this.config.hour24 === false) h = (h + 11) % 12 + 1
        return localization_snprintf(this.config.hour24 === false ? '%d:%02d' : '%02d:%02d', h, m)
    },
    // Local weather beside the hub (config.local): the temperature, and rain as the time it starts
    // ("RAIN 14:15") or, once it has, the time left in the event card's steps ("RAIN 2h", "RAIN 40m"; just
    // "RAIN" with no end in the forecast). The phone sends the times, so this runs on with the phone away;
    // the rain pill hides when there's none in the forecast or it has stopped.
    local_lines: function () {
        var l = this.config.local || {}, now = get_unix_time()
        var rain = ''
        if (l.rain && now < l.rain) rain = 'RAIN ' + this.clock_text(l.rain)
        else if (l.rain && !l.dry) rain = 'RAIN'
        else if (l.rain && now < l.dry) rain = 'RAIN ' + this.countdown(l.dry - now)
        return { temp: l.temp ? String(l.temp) : '', rain: rain }
    },
    // Seconds until the rain pill's text changes (0: it won't).
    rain_change: function () {
        var l = this.config.local || {}, now = get_unix_time()
        if (!l.rain) return 0
        if (now < l.rain) return l.rain - now
        return l.dry > now ? Math.min(this.countdown_change(l.dry - now), l.dry - now) : 0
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
    // The second zone's offset from UTC in seconds, switching by itself at its next DST change.
    zone_offset: function () {
        var z = this.config.tz2
        if (!z || !z.label || z.label === 'Z') return 0
        if (z.until && get_unix_time() >= z.until && z.next !== undefined) return Number(z.next) || 0
        return Number(z.offset) || 0
    },
    zone_seconds: function () { return ((get_unix_time() + this.zone_offset()) % 86400 + 86400) % 86400 },
    // "14Z" for UTC, else "LON 18".
    zone_text: function () {
        var z = this.config.tz2
        var h = Math.floor(this.zone_seconds() / 3600)
        if (!z || !z.label || z.label === 'Z') return localization_snprintf('%02dZ', h)
        return String(z.label).substring(0, 3) + ' ' + localization_snprintf('%02d', h)
    },
    icons: function () {
        var out = []
        var names = this.config.icons || []
        for (var i = 0; i < names.length; i++) {
            if (this.icon_images[names[i]]) out.push(this.icon_images[names[i]])
        }
        if (get_common().app_status !== 'connected') out.push(this.icon_images.no_phone)
        return out.slice(0, 5)
    },
    // A report older than 55 minutes shows "-", decided here so a lost phone can't leave it looking
    // current (METARs come hourly; the phone fetches a few minutes after the next is due).
    wx_max_age: 3300,
    wx_stale_at: function () {
        var wx = this.config.wx
        return wx && wx.obs ? Number(wx.obs) + this.wx_max_age : 0
    },
    // { shown, line }: the airport pill. Out of date it reads "KPAE -" until the phone sends a new report.
    wx_lines: function () {
        var wx = this.config.wx
        if (!wx || !wx.apt) return { shown: false, line: ' ' }
        if (!wx.cat) return { shown: true, line: 'NO DATA' }
        if (get_unix_time() >= this.wx_stale_at()) return { shown: true, line: wx.apt + ' -' }
        return { shown: true, line: this.wx_line(wx) }
    },
    // "VFR · BKN045 · 27008": category, ceiling, wind, as many as fit. When they don't, VFR drops the ceiling
    // first (it rarely matters then) and anything else drops the wind (the ceiling is why it isn't VFR).
    wx_line: function (wx) {
        var cat = String(wx.cat), ceil = String(wx.ceil || ''), wind = String(wx.wind || '')
        var order = cat === 'VFR' ? [cat, wind, ceil] : [cat, ceil, wind]
        var keep = []
        for (var i = 0; i < order.length; i++) if (order[i]) keep.push(order[i])
        while (keep.length > 1 && this.text_width(this.wx_join(keep, [cat, ceil, wind])) > this.wx_room) keep.pop()
        return this.wx_join(keep, [cat, ceil, wind])
    },
    wx_join: function (keep, order) {
        var out = []
        for (var i = 0; i < order.length; i++) if (order[i] && keep.indexOf(order[i]) >= 0) out.push(order[i])
        return out.join(' \u00b7 ')
    },
    // The joined pill's text room (art/layouts.py WX_W - 2 * LINE_PAD = 138, less 2 for error), and the
    // watch font's widths at 13 ppem, measured from photos of the face (2026-12-15): most capitals and
    // digits 7.3 px, M and W wider.
    wx_room: 136,
    text_width: function (s) {
        var w = 0
        for (var i = 0; i < s.length; i++) {
            var c = s.charAt(i)
            w += c === ' ' ? 3.5 : c === '\u00b7' || c === 'I' ? 3.5 : c === '/' ? 5 : c === 'M' || c === 'W' ? 9.5 : 7.3
        }
        return w
    },
    // iOS doesn't let the phone app run timers in the background, but a request from the watch wakes it (as
    // a flick does). So the face asks for new weather every wx.poll seconds (the app's Update Every), and
    // once its report is out of date every 5 minutes (15 after half an hour) until a new one comes. The
    // phone sends only what changed, so an ask with nothing new costs the e-ink nothing.
    last_wx_ask: 0,
    wx_next_ask: function () {
        var wx = this.config.wx
        if (!wx || !wx.apt) return 0
        var poll = Number(wx.poll) || 0
        var next = poll > 0 ? this.last_wx_ask + poll : 0
        var stale = this.wx_stale_at()
        if (stale > 0) {
            var retry = Math.max(stale, this.last_wx_ask + (get_unix_time() - stale < 1800 ? 300 : 900))
            next = next ? Math.min(next, retry) : retry
        }
        return next
    },
    ask_wx: function () {
        var next = this.wx_next_ask(), now = get_unix_time()
        if (!next || now < next || get_common().app_status !== 'connected') return
        this.last_wx_ask = now
        req_data(this.node_name, '"type": "wx_refresh"', 30000, true)
    },
    // Wakes at the next UTC hour, local midnight, event start, countdown step or report expiry.
    schedule_tick: function () {
        var now = get_unix_time()
        var wait = Math.min(3600 - this.zone_seconds() % 3600, 86400 - ((now + this.offset_seconds()) % 86400 + 86400) % 86400)
        var z = this.config.tz2
        if (z && z.until > now) wait = Math.min(wait, z.until - now)
        var e = this.next_event()
        if (e) wait = Math.min(wait, e.start - now, this.countdown_change(e.start - now))
        var stale = this.wx_stale_at()
        if (stale > now) wait = Math.min(wait, stale - now)
        var ask = this.wx_next_ask()
        if (ask > now) wait = Math.min(wait, ask - now)
        var rain = this.rain_change()
        if (rain > 0) wait = Math.min(wait, rain)
        stop_timer(this.node_name, 'tick')
        start_timer(this.node_name, 'tick', (wait + 1) * 1000)
    },
    draw: function (response, force) {
        var icons = this.icons()
        var lines = this.next_event_lines()
        var wx = this.wx_lines()
        var here = this.local_lines()
        var f = this.frames
        var info = {
            json_file: 'face_' + icons.length,
            date: this.date_text(),
            utc: this.zone_text(),
            wx_line: wx.line,
            rain: here.rain || ' ',
            temp: here.temp || ' ',
            when: lines.when,
            title: lines.title,
            f_wx: this.frame('pill', f.wx, wx.shown),
            f_rain: this.frame('pill', f.rain, here.rain !== ''),
            f_temp: this.frame('pill', f.temp, here.temp !== ''),
            f_card: this.frame('card', f.card, lines.shown)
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
    // A wrist flick: spin the hands once round (as Gadgetbridge's open-source face does), redraw fully
    // (clears e-ink ghosting) and ask the phone for fresh data, at most once a minute.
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
            this.last_wx_ask = now // the phone fetches weather for a flick too
            req_data(this.node_name, '"type": "face_refresh"', 30000, true)
        }
    },
    // The hands show the second time zone for 6 seconds (a hybrid's hands are its only analog display),
    // then go back to local time on the 'hands' timer, as after a flick.
    show_zone: function (response) {
        var t = this.zone_seconds()
        var h = Math.floor(t / 3600), m = Math.floor(t / 60) % 60
        disable_time_telling()
        this.spin_until = get_unix_time() + 7
        response.move_hands((h % 12) * 30 + m / 2, m * 6, false)
        stop_timer(this.node_name, 'hands')
        start_timer(this.node_name, 'hands', 6000)
    },
    // With a custom face showing, the watch hands button presses to the face, which opens the assigned
    // app itself (Gadgetbridge's open-source face does the same with button_assignments), or runs one of
    // its own actions.
    open_assigned: function (event, response) {
        var list = this.config.button_assignments || []
        for (var i = 0; i < list.length; i++) {
            if (list[i] && list[i].button_evt === event.type) {
                var name = list[i].name
                if (name === 'faceRefresh') this.refresh(response)
                else if (name === 'faceZone') this.show_zone(response)
                else response.open_app(name)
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
                if (!self.last_wx_ask) self.last_wx_ask = get_unix_time() // the phone sends all on connect
                self.tell_time(response)
                self.draw(response, true)
                self.schedule_tick()
            }
        }
        if (state === 'face' && phase === 'during') {
            return function (self, state_machine, event, response) {
                if (self.open_assigned(event, response)) return
                if (event.type === 'flick_away') {
                    self.refresh(response)
                } else if (event.type === 'timer_expired' && is_this_timer_expired(event, self.node_name, 'hands')) {
                    self.spin_until = 0
                    self.tell_time(response) // the spin or zone is over: back to local time
                } else if (event.type === 'time_telling_update') {
                    if (!self.spinning()) self.tell_time(response) // every 20 s; no redraw
                } else if (event.type === 'timer_expired' && is_this_timer_expired(event, self.node_name, 'tick')) {
                    self.draw(response, false)
                    self.ask_wx()
                    self.schedule_tick()
                } else if (event.type === 'node_config_update' || event.type === 'common_update') {
                    self.draw(response, false) // redraws only if what's shown changed
                    if (event.type === 'common_update') self.ask_wx() // e.g. the phone is back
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
