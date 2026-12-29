// The steps of `Place`, and what `PlaceAgain` of the extension says of them, with a window of lies and no desktop:
// `gjs -m scripts/tests/linux-place.js`.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {F11, place, swap} from '../../Resources/linux/versailles@versailles.dev/place.js';

const check = (is, said) => { if (!is) throw new Error(said); };

/** A window that does what the shell does, and keeps what was done to it. `frame` is where it is; `restored` is the frame it
 *  returns to out of full screen or maximized, as the shell keeps it. `onMove` may refuse the size asked. */
function fakeWindow({frame = {x: 345, y: 153, width: 800, height: 600}, restored = null, full = false, flags = 0,
    movable = true, resizable = true, area = {x: 0, y: 32, width: 1920, height: 1048}, onMove = null} = {}) {
    const calls = [];
    const window = {
        calls, frame: {...frame}, full, flags, restored: restored ?? {...frame}, area,
        is_fullscreen: () => window.full,
        get_maximize_flags: () => window.flags,
        get_frame_rect: () => ({...window.frame}),
        unmake_fullscreen: () => { calls.push('unmake_fullscreen'); window.full = false; window.frame = {...window.restored}; },
        make_fullscreen: () => { calls.push('make_fullscreen'); window.full = true; },
        unmaximize: () => { calls.push('unmaximize'); window.flags = 0; window.frame = {...window.restored}; },
        set_maximize_flags: f => { calls.push(`set_maximize_flags:${f}`); window.flags = f; },
        get_monitor: () => 0,
        allows_move: () => movable,
        allows_resize: () => resizable,
        get_work_area_current_monitor: () => window.area,
        move_resize_frame: (_user, x, y, width, height) => {
            calls.push(`move:${x},${y},${width},${height}`);
            if (onMove && !onMove(x, y, width, height)) return;
            window.frame = {x, y, width, height};
        },
    };
    return window;
}

// A clock that does not wait: each `now()` is 16 ms later, so the loop of 1 s takes 63 rounds.
function fakeClock() {
    let time = 0;
    return () => (time += 16);
}

const LEFT = [0, 0, 0.5, 1];

// 1. A browser in full screen leaves it with F11, not by the shell: Chrome taken out by the shell leaves its notice about Esc.
{
    const window = fakeWindow({full: true, restored: {x: 345, y: 153, width: 800, height: 600}});
    const pressed = [];
    const answer = await place(window, LEFT, {byKey: true, keys: symbols => pressed.push(...symbols), now: fakeClock()});
    check(answer === true, `A browser that goes there: ${answer}`);
    check(pressed.join() === String(F11), `F11 is pressed, not ${pressed}`);
    check(!window.calls.includes('unmake_fullscreen'), 'The shell does not take the browser out of full screen');
    check(window.frame.x === 0 && window.frame.width === 960, `It goes to the left half: ${JSON.stringify(window.frame)}`);
}

// 2. A window that will not move or be resized is put back as it was: full screen, and the frame from before it.
{
    const window = fakeWindow({full: true, movable: false, restored: {x: 345, y: 153, width: 800, height: 600}});
    const answer = await place(window, LEFT, {now: fakeClock()});
    check(answer === 'refused', `A window that will not move: ${answer}`);
    check(window.full, 'It is back in full screen');
    check(window.calls.includes('make_fullscreen'), 'Full screen is asked back');
    check(window.frame.x === 345 && window.frame.y === 153 && window.frame.width === 800,
        `Its old frame comes back, not (0,0): ${JSON.stringify(window.frame)}`);
}

// 3. A maximized window that does not fit goes back maximized, with the frame from before it was maximized.
{
    const window = fakeWindow({flags: 3, restored: {x: 345, y: 153, width: 800, height: 600}, onMove: () => false});
    const answer = await place(window, LEFT, {now: fakeClock()});
    check(answer === 'timeout', `A window that never takes the size: ${answer}`);
    check(window.flags === 3, `It is back maximized: ${window.flags}`);
    check(window.calls.includes('set_maximize_flags:3'), 'The flags are asked back');
    check(window.frame.x === 345 && window.frame.y === 153, `Its old frame comes back: ${JSON.stringify(window.frame)}`);
}

// 4. The person takes the window in the hand mid-move: the loop stops at once, nothing is put back and nothing more is done.
{
    const window = fakeWindow({onMove: () => false});
    let rounds = 0;
    const answer = await place(window, LEFT, {taken: () => ++rounds > 2, now: fakeClock()});
    check(answer === 'taken', `Taken by the person: ${answer}`);
    check(rounds <= 3, `It stops at once: ${rounds} rounds`);
    const moves = window.calls.filter(c => c.startsWith('move:'));
    check(moves.length <= 2, `No more moves after that: ${moves.length}`);
    check(!window.calls.some(c => c.includes('set_maximize') || c === 'make_fullscreen'), 'Nothing is put back');
}

// 5. A window that fits goes there, and the answer is `true`.
{
    const window = fakeWindow();
    const answer = await place(window, LEFT, {now: fakeClock()});
    check(answer === true, `It goes: ${answer}`);
    check(window.frame.x === 0 && window.frame.y === 32 && window.frame.width === 960 && window.frame.height === 1048,
        `On the left half of the work area: ${JSON.stringify(window.frame)}`);
}

// 6. A window that never gets there and never refuses says "timeout", and is put back where it was.
{
    const before = {x: 345, y: 153, width: 800, height: 600};
    const window = fakeWindow({frame: before, onMove: () => false});
    const answer = await place(window, LEFT, {now: fakeClock()});
    check(answer === 'timeout', `Out of time, not refused: ${answer}`);
    check(window.frame.x === before.x && window.frame.y === before.y && window.frame.width === before.width,
        `It is back where it was: ${JSON.stringify(window.frame)}`);
}

// 7. A place outside the screen is refused before anything is done.
{
    const window = fakeWindow();
    let threw = false;
    try { await place(window, [0.8, 0, 0.5, 1], {now: fakeClock()}); } catch { threw = true; }
    check(threw, 'A place that does not fit is refused');
    check(window.calls.length === 0, 'Nothing was done to the window');
}

// 8. One that has to be left alone is left as it is by then, before the first move or after it, and nothing is put back.
{
    const never = fakeWindow({flags: 3});
    check(await place(never, LEFT, {isLeft: () => true, now: fakeClock()}) === 'left' && never.calls.length === 0, `Left before anything: ${never.calls}`);
    const window = fakeWindow({onMove: () => false});
    let asked = 0;
    const answer = await place(window, LEFT, {isLeft: () => ++asked > 2, now: fakeClock()});
    check(answer === 'left', `Left on its way: ${answer}`);
    check(window.calls.length === 1, `Only the first move was made: ${window.calls}`);
}

/** The `extension.js` itself, with stand-ins for what only the shell has: its imports are taken out and these take their names. */
async function extension() {
    const folder = Gio.File.new_for_uri(import.meta.url).resolve_relative_path('../../../Resources/linux/versailles@versailles.dev');
    const [, bytes] = folder.get_child('extension.js').load_contents(null);
    globalThis.standIns = {
        Gio, GLib, Clutter: {}, Extension: class {}, NAME: 'dev.versailles.Test',
        Main: {overview: {visible: false}, layoutManager: {modalDialogGroup: {get_children: () => []}}},
    };
    const source = `const {${Object.keys(globalThis.standIns)}} = globalThis.standIns;\n`
        + `import {isOn, place, spot, swap} from '${folder.get_child('place.js').get_uri()}';\n`
        + new TextDecoder().decode(bytes).replace(/^import .*$/gm, '');
    const file = `${GLib.dir_make_tmp('versailles-place-XXXXXX')}/extension.js`;
    GLib.file_set_contents(file, source);
    return (await import(GLib.filename_to_uri(file, null))).default;
}

// 9. `PlaceAgain` says "put" only for a window that went: `Place` says why one did not in a word, which is true too.
{
    const Versailles = await extension();
    for (const [how, said] of [[{}, 'put'], [{movable: false}, 'left'], [{onMove: () => false}, 'left']]) {
        const window = fakeWindow(how), {x, y, width, height} = window.frame;
        globalThis.global = {display: {focus_window: window, get_monitor_scale: () => 1, connect: () => 1, disconnect: () => {}}};
        const shell = Object.assign(Object.create(Versailles.prototype),
            {_isOn: true, _touched: 0, _left: new WeakMap(), _window: () => window});
        const answer = await shell.call({}, 'PlaceAgain', {id: 7, part: LEFT, since: 1, attempt: 1, seen: [x, y, width, height]});
        check(answer === said, `PlaceAgain says "${answer}", not "${said}"`);
        // Past every reason to leave it alone before the move.
        check(how.movable === false || window.calls.some(c => c.startsWith('move:')), `It was moved: ${window.calls}`);
    }
}

// 10. Two windows swap frames together, each to the size and place the other had.
{
    const first = fakeWindow({frame: {x: 0, y: 32, width: 960, height: 1048}});
    const second = fakeWindow({frame: {x: 960, y: 32, width: 960, height: 1048}});
    const answer = await swap([
        {window: first, to: [960, 32, 960, 1048], place: [0.5, 0, 0.5, 1]},
        {window: second, to: [0, 32, 960, 1048], place: [0, 0, 0.5, 1]},
    ], {now: fakeClock(), scale: () => 1});
    check(answer === true, `The swap goes: ${answer}`);
    check(first.frame.x === 960 && first.frame.width === 960, `First goes right: ${JSON.stringify(first.frame)}`);
    check(second.frame.x === 0 && second.frame.width === 960, `Second goes left: ${JSON.stringify(second.frame)}`);
    const moves = first.calls.filter(c => c.startsWith('move:'));
    check(moves.length >= 1 && moves[0] === 'move:960,32,960,1048', `It is told the frame at once: ${moves}`);
}

// 11. A window that refuses that size keeps its own and leans on the right edge of the place.
{
    const fixed = fakeWindow({frame: {x: 0, y: 32, width: 600, height: 800},
        onMove: (x, y, width, height) => {
            if (width !== 600 || height !== 800) return false;
            fixed.frame = {x, y, width, height};
        }});
    const flexible = fakeWindow({frame: {x: 1000, y: 32, width: 900, height: 800}});
    const answer = await swap([
        {window: fixed, to: [1000, 32, 900, 800], place: [0.5, 0, 0.5, 1]},
        {window: flexible, to: [0, 32, 600, 800], place: [0, 0, 0.5, 1]},
    ], {now: fakeClock(), scale: () => 1});
    check(answer === true, `Kept its size and went: ${answer}`);
    check(fixed.frame.width === 600 && fixed.frame.x === 1320, `It leans on the right edge of the right half: ${JSON.stringify(fixed.frame)}`);
}

// 12. A window in full screen is named before anything moves, and none is touched.
{
    const full = fakeWindow({full: true});
    const other = fakeWindow();
    const before = {...other.frame};
    const answer = await swap([
        {window: full, to: [960, 32, 960, 1048], place: [0.5, 0, 0.5, 1]},
        {window: other, to: [0, 32, 960, 1048], place: [0, 0, 0.5, 1]},
    ], {now: fakeClock(), scale: () => 1});
    check(answer && answer.why === 'fullScreen' && answer.blocked === 0, `Full screen is named: ${JSON.stringify(answer)}`);
    check(other.frame.x === before.x && !other.calls.some(c => c.startsWith('move:')), 'Nothing moved');
}

// 13. A window that never takes the place is put back as it was.
{
    const stuck = fakeWindow({frame: {x: 0, y: 32, width: 960, height: 1048}, onMove: () => false});
    const other = fakeWindow({frame: {x: 960, y: 32, width: 960, height: 1048}});
    const answer = await swap([
        {window: stuck, to: [960, 32, 960, 1048], place: [0.5, 0, 0.5, 1]},
        {window: other, to: [0, 32, 960, 1048], place: [0, 0, 0.5, 1]},
    ], {now: fakeClock(), scale: () => 1});
    check(answer === 'refused', `Refused: ${answer}`);
    check(stuck.frame.x === 0 && other.frame.x === 960, `Both put back: ${JSON.stringify(stuck.frame)} ${JSON.stringify(other.frame)}`);
}

// 14. A half snapped with Super+Arrow (only one maximize direction) is still swapped; both directions are maximized.
{
    for (const flags of [1, 2]) {
        const left = fakeWindow({frame: {x: 0, y: 32, width: 960, height: 1048}, flags, restored: {x: 0, y: 32, width: 960, height: 1048}});
        const right = fakeWindow({frame: {x: 960, y: 32, width: 960, height: 1048}});
        const answer = await swap([
            {window: left, to: [960, 32, 960, 1048], place: [0.5, 0, 0.5, 1]},
            {window: right, to: [0, 32, 960, 1048], place: [0, 0, 0.5, 1]},
        ], {now: fakeClock(), scale: () => 1});
        check(answer === true, `One maximize direction (${flags}) is not maximized: ${JSON.stringify(answer)}`);
        check(left.calls.includes('unmaximize'), `The one-way mark is cleared: ${left.calls}`);
        check(left.frame.x === 960 && right.frame.x === 0, `Both swap: ${JSON.stringify(left.frame)} ${JSON.stringify(right.frame)}`);
    }
    const both = fakeWindow({flags: 3});
    const answer = await swap([{window: both, to: [960, 32, 960, 1048], place: [0.5, 0, 0.5, 1]}], {now: fakeClock(), scale: () => 1});
    check(answer && answer.why === 'maximized', `Both directions together are maximized: ${JSON.stringify(answer)}`);
}

// 15. The person grabbed one window: the other is put back, and the held one is not moved by restore.
{
    const first = fakeWindow({frame: {x: 0, y: 32, width: 960, height: 1048}});
    const second = fakeWindow({frame: {x: 960, y: 32, width: 960, height: 1048}});
    const answer = await swap([
        {window: first, to: [960, 32, 960, 1048], place: [0.5, 0, 0.5, 1]},
        {window: second, to: [0, 32, 960, 1048], place: [0, 0, 0.5, 1]},
    ], {taken: index => index === 1, now: fakeClock(), scale: () => 1});
    check(answer === 'taken', `Taken by the person: ${answer}`);
    check(first.frame.x === 0 && first.frame.width === 960, `The other is put back: ${JSON.stringify(first.frame)}`);
    const movedBack = second.calls.filter(c => c.startsWith('move:'));
    check(movedBack.length === 1 && movedBack[0] === 'move:0,32,960,1048', `The held window is not moved by restore: ${second.calls}`);
}

// 16. `windows.js` says maximized only when both directions are: Super+Arrow in one direction is a half.
async function describeWindow() {
    const folder = Gio.File.new_for_uri(import.meta.url).resolve_relative_path('../../../Resources/linux/versailles@versailles.dev');
    const [, bytes] = folder.get_child('windows.js').load_contents(null);
    globalThis.windowStandIns = {
        GLib: {get_monotonic_time: () => 0}, Meta: {WindowClientType: {X11: 1}}, Mtk: {Rectangle: class {}},
        Shell: {WindowTracker: {get_default: () => ({get_window_app: () => null})}}, Main: {},
    };
    const source = `const {${Object.keys(globalThis.windowStandIns)}} = globalThis.windowStandIns;\n`
        + new TextDecoder().decode(bytes).replace(/^import .*$/gm, '');
    const file = `${GLib.dir_make_tmp('versailles-windows-XXXXXX')}/windows.js`;
    GLib.file_set_contents(file, source);
    return (await import(GLib.filename_to_uri(file, null))).describe;
}
{
    const describe = await describeWindow();
    globalThis.global = {workspace_manager: {get_active_workspace: () => ({})}};
    for (const [flags, expected] of [[1, false], [2, false], [3, true]]) {
        const actor = {
            visible: true,
            meta_window: {
                get_id: () => 1, get_pid: () => 2, get_title: () => '', get_window_type: () => 0, get_wm_class: () => null,
                get_frame_rect: () => ({x: 0, y: 0, width: 960, height: 1048}),
                get_buffer_rect: () => ({x: 100, y: 0, width: 960, height: 1048}),
                has_focus: () => true, get_client_type: () => 0, is_fullscreen: () => false,
                get_maximize_flags: () => flags, minimized: false,
                showing_on_its_workspace: () => true, located_on_workspace: () => true,
            },
        };
        const maximized = describe(actor).maximized;
        check(maximized === expected, `Maximize flags ${flags} describe as maximized=${maximized}, not ${expected}`);
    }
}

// 17. A half snapped with Super+Arrow goes back exactly where it was when the swap is refused; the mark is not put back.
{
    const leftFrame = {x: 0, y: 32, width: 960, height: 1048};
    const snapped = fakeWindow({frame: leftFrame, flags: 2, restored: {x: 300, y: 200, width: 700, height: 500}});
    const stuck = fakeWindow({frame: {x: 960, y: 32, width: 960, height: 1048}, onMove: () => false});
    const answer = await swap([
        {window: snapped, to: [960, 32, 960, 1048], place: [0.5, 0, 0.5, 1]},
        {window: stuck, to: [0, 32, 960, 1048], place: [0, 0, 0.5, 1]},
    ], {now: fakeClock(), scale: () => 1});
    check(answer === 'refused', `Refused: ${answer}`);
    check(snapped.frame.x === leftFrame.x && snapped.frame.y === leftFrame.y
        && snapped.frame.width === leftFrame.width && snapped.frame.height === leftFrame.height,
        `The snapped window goes back exactly where it was: ${JSON.stringify(snapped.frame)}`);
    check(!snapped.calls.includes('set_maximize_flags:2'), `The one-way mark is not put back: ${snapped.calls}`);
}

// 18. A snapped window is also put back after unmaximize when the person grabs the other window.
{
    const leftFrame = {x: 0, y: 32, width: 960, height: 1048};
    const snapped = fakeWindow({frame: leftFrame, flags: 2, restored: {x: 300, y: 200, width: 700, height: 500}});
    const other = fakeWindow({frame: {x: 960, y: 32, width: 960, height: 1048}});
    const answer = await swap([
        {window: snapped, to: [960, 32, 960, 1048], place: [0.5, 0, 0.5, 1]},
        {window: other, to: [0, 32, 960, 1048], place: [0, 0, 0.5, 1]},
    ], {taken: index => index === 1, now: fakeClock(), scale: () => 1});
    check(answer === 'taken', `Taken by the person: ${answer}`);
    check(snapped.frame.x === leftFrame.x && snapped.frame.y === leftFrame.y
        && snapped.frame.width === leftFrame.width && snapped.frame.height === leftFrame.height,
        `The snapped window goes back exactly where it was: ${JSON.stringify(snapped.frame)}`);
    check(other.calls.length === 0, `The held window is not moved: ${other.calls}`);
}

print('linux-place: all 18 cases passed');
