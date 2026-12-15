import Foundation
import FossilKit

/// Starter project written by `hrtool init`. Uses the firmware's JS API as documented by the
/// Fossil-HR-SDK (DOCUMENTATION.md): a `state_machine`, `response.draw` with `layout_parser_json`,
/// and button events such as `top_short_press_release`.
enum Template {
    static func appJS(title: String) -> String {
        let title = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") // JS string literal
        return #"""
        return {
            node_name: '',
            manifest: {
                timers: []
            },
            persist: {},
            config: {},
            count: 0,
            selected: 0,
            options: ['Count up', 'Count down', 'Reset'],

            handler: function (event, response) {
                this.wrap_event(event)
                this.wrap_response(response)
                this.state_machine.handle_event(event, response)
            },
            log: function (object) {
                req_data(this.node_name, '"type": "log", "data":' + JSON.stringify(object), 999999, true)
            },
            draw: function (response) {
                response.draw_screen(this.node_name, true, {
                    json_file: 'main_layout',
                    is_header_selected: false,
                    selected_option: this.selected,
                    header: localization_snprintf('%s %d', '\#(title)', this.count),
                    options: this.options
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
                    state_machine.d('main')
                } else if (event.type === 'middle_hold') {
                    response.go_home(true)
                }
            },
            handle_state_specific_event: function (state, phase) {
                if (state === 'main' && phase === 'entry') {
                    return function (self, response) {
                        response.move_hands(270, 90, false) // park the hands out of the way
                        self.draw(response)
                    }
                }
                if (state === 'main' && phase === 'during') {
                    return function (self, state_machine, event, response) {
                        if (event.type === 'top_short_press_release') {
                            self.selected = (self.selected + self.options.length - 1) % self.options.length
                        } else if (event.type === 'bottom_short_press_release') {
                            self.selected = (self.selected + 1) % self.options.length
                        } else if (event.type === 'middle_short_press_release') {
                            if (self.selected === 0) self.count++
                            else if (self.selected === 1) self.count--
                            else self.count = 0
                            self.log({ count: self.count })
                        } else {
                            return
                        }
                        self.draw(response)
                    }
                }
            },
            init: function () {
                this.state_machine = new state_machine(this, this.handle_global_event,
                    this.handle_state_specific_event, undefined, 'background')
                this.wrap_state_machine(this.state_machine)
            }
        }

        """#
    }

    static let layout = #"""
    [
        {
            "id": 0,
            "type": "wapp_template",
            "header_icon": "icHome",
            "title_string": "#header",
            "is_header_selected": "#is_header_selected",
            "dimension": { "type": "rigid", "width": 240, "height": 240 },
            "placement": { "type": "absolute", "left": 0, "top": 0 },
            "visible": true,
            "inversion": false
        },
        {
            "id": 1,
            "parent_id": 0,
            "type": "option_menu",
            "options": "#options",
            "option_selected": "#selected_option",
            "is_translate": false,
            "dimension": { "type": "rigid", "width": 240, "height": 66 },
            "placement": { "type": "absolute", "left": 0, "top": 150 },
            "visible": true,
            "inversion": false
        }
    ]
    """#

    static let makefile = #"""
    # make check     lint + ES5 compile check
    # make test      run tests/*.hrtest in the emulator
    # make run       try it in the emulator (keys: t/m/b press, T/M/B hold, q quit)
    # make dev       rebuild + reinstall on every save (needs HR_PHONE / HR_TOKEN from the iPhone app)
    # make install   build and install once
    HRTOOL ?= hrtool
    all: check test build
    check:
    	$(HRTOOL) check .
    test:
    	$(HRTOOL) test .
    run:
    	$(HRTOOL) emulate .
    dev:
    	$(HRTOOL) dev .
    build:
    	$(HRTOOL) build .
    install: build
    	$(HRTOOL) install build/*.wapp
    clean:
    	rm -rf build/files/code build/*.wapp .hremu
    .PHONY: all check test run dev build install clean

    """#

    static let gitignore = """
    .hremu/
    build/files/code/
    build/*.wapp

    """

    /// A first test for the counter template (see EmulatorScript for the step language).
    static func test(title: String) -> String {
        let title = title.replacingOccurrences(of: "\"", with: "\\\"") // .hrtest quoted string
        return """
        # Runs in the emulator: `hrtool test .`  (steps: open, press/hold top|middle|bottom, wait 2s,
        # expect text "…", expect request log, expect hands H M, expect value path=json, snapshot x.png)
        open
        expect text "\(title) 0"
        expect hands 270 90
        press middle
        expect text "\(title) 1"
        expect request log
        press bottom
        press middle
        expect text "\(title) 0"
        hold middle
        expect closed

        """
    }

    /// Simple generated icons so a fresh project builds without any image editing.
    static func icons() -> [(String, GrayImage)] {
        func circleIcon(_ size: Int, ring: Double) -> GrayImage {
            DefaultIcons.render(size) { x, y in
                let c = Double(size) / 2, r = c - ring
                let d = ((x - c) * (x - c) + (y - c) * (y - c)).squareRoot()
                return abs(d - r) <= ring / 2 || d < r * 0.35
            }
        }
        let home = DefaultIcons.render(14) { x, y in
            (y >= 6 && y <= 13 && x >= 2 && x <= 12) || (y < 7 && abs(x - 7) <= y)
        }
        return [("!icon_lg", circleIcon(44, ring: 4)), ("!icon_sm", circleIcon(44, ring: 4)), ("icHome", home)]
    }
}
