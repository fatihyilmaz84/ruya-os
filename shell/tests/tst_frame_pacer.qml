import QtQuick
import QtTest
import RuyaShell

// FramePacer (RUY-2559, ADR-075): when a frame starts while an app is in front, on a fake clock and a fake
// screen (FramePacerBench.h). Every check returns "" or what is wrong.
TestCase {
    name: "FramePacer"
    when: windowShown

    function init() {
        verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
    }

    function test_every_vblank_gets_one_fresh_picture_data() {
        return [
            { tag: "50 Hz", hz: 50, start: 4.5 },
            { tag: "59.94 Hz", hz: 60000 / 1001, start: 4.5 },
            { tag: "60 Hz", hz: 60, start: 4.5 },
            { tag: "120 Hz", hz: 120, start: 1000 / 120 / 3 },
        ]
    }
    function test_every_vblank_gets_one_fresh_picture(data) {
        compare(framePacerBench.rate(data.hz, data.start), "")
    }

    function test_the_refresh_is_measured() { compare(framePacerBench.wrongModeRate(), "") }
    function test_switched_off_nothing_changes() { compare(framePacerBench.off(), "") }
    function test_only_the_value_1_switches_it_on() { compare(framePacerBench.switchValue(), "") }
    function test_without_an_app_in_front_nothing_is_held() { compare(framePacerBench.noApp(), "") }
    function test_without_a_clock_frames_are_drawn_as_before() { compare(framePacerBench.noClock(), "") }
    function test_a_stamp_from_another_clock_is_no_clock() { compare(framePacerBench.clockFromElsewhere(), "") }
    function test_several_requests_are_held_as_one() { compare(framePacerBench.oneHeld(), "") }
    function test_one_frame_per_vblank() { compare(framePacerBench.onePerVblank(), "") }
    function test_a_late_request_goes_to_the_next_vblank() { compare(framePacerBench.lateRequest(), "") }
    function test_a_slow_frame_raises_the_budget_at_once() { compare(framePacerBench.slowFrame(), "") }
    function test_a_missed_vblank_raises_the_budget_a_step() { compare(framePacerBench.missedVblank(), "") }
    function test_a_picture_in_flight_at_the_deadline_costs_one_step() { compare(framePacerBench.pictureInFlight(), "") }
    function test_over_half_a_refresh_it_stands_back() { compare(framePacerBench.overHalf(), "") }
    function test_another_app_starts_without_the_pause() { compare(framePacerBench.anotherApp(), "") }
    function test_leaving_the_front_releases_the_frame() { compare(framePacerBench.leavesFront(), "") }
    function test_switching_off_releases_the_frame() { compare(framePacerBench.switchedOffUnderWay(), "") }
    function test_the_window_goes_while_a_frame_is_held() { compare(framePacerBench.windowGone(), "") }
    function test_no_frame_is_held_past_two_refreshes() { compare(framePacerBench.safetyLimit(), "") }
}
