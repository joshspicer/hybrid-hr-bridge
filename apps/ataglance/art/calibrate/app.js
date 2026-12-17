// At a Glance calibration face: where does the watch's font sit in a pill? Each pill's text is moved down
// by the pixels it shows ("-2 WED" = 2 px up), around art/layouts.py TEXT_DY. The hands park at 3 o'clock,
// out of the way. Select At a Glance again in the iPhone app to leave. Built by art/calibrate.sh.
return {
    node_name: '',
    manifest: { timers: [] },
    persist: { version: 1, data: [] },
    config: {},
    shifts: [-4, -3, -2, -1, 0, 1, 2, 3, 4, 5], // as art/layouts.py CAL_SHIFTS

    handler: function (event, response) {
        if (event.type === 'system_state_update' && event.de === true && event.le === 'visible') {
            disable_time_telling()
            response.move = { h: 90, m: 90, is_relative: false }
            var info = { json_file: 'face_0' }
            for (var i = 0; i < this.shifts.length; i++) {
                var s = this.shifts[i]
                info['c' + i] = (s > 0 ? '+' : '') + s + ' WED'
            }
            response.draw = { update_type: 'gc4' }
            response.draw[this.node_name] = { layout_function: 'layout_parser_json', layout_info: info }
        }
    },
    init: function () {}
}
