// Putting a window on a part of its screen, worked out without a desktop: `scripts/tests/linux-place.js` tries it with a window
// of lies. The shell does the moving; here is the order of the steps, what is kept to put back and when the person takes over.
import GLib from 'gi://GLib';

/** How long a window may take to go where it is put, in milliseconds. */
export const PLACED_MS = 1000;

const later = ms => new Promise(done => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    done();
    return GLib.SOURCE_REMOVE;
}));

/** Where `part` of the screen of a window is: [x, y, width, height], from 0 to 1, of what the bar of the shell leaves free there. */
export const spot = (window, [x, y, width, height]) => {
    const area = window.get_work_area_current_monitor();
    const left = area.x + Math.round(area.width * x), right = area.x + Math.round(area.width * (x + width));
    const top = area.y + Math.round(area.height * y), bottom = area.y + Math.round(area.height * (y + height));
    return [left, top, right - left, bottom - top];
};
export const isOn = (window, [left, top, width, height], scale) => {
    // A terminal keeps to whole letters, and so stays a little smaller.
    const letter = 40 * scale, frame = window.get_frame_rect();
    return Math.abs(frame.x - left) <= 2 && Math.abs(frame.y - top) <= 2
        && Math.abs(frame.width - width) <= letter && Math.abs(frame.height - height) <= letter;
};

/**
 * Puts `window` on `part` ([x, y, width, height], from 0 to 1) of its work area. What it answers says why it did not go:
 * `true` there; `"refused"` when the window will not move or be resized; `"timeout"` when the time ran out first; `"taken"`
 * when the person took the window in the hand meanwhile, and nothing more is done to it. On `"refused"` and `"timeout"` the
 * window is put back as it was: full screen, maximized and the frame it had before those. `byKey` leaves a browser's full
 * screen with F11, as `FullScreen` does: taken out by the shell, Chrome leaves its notice about Esc on the screen for good.
 * `keys` presses them; `taken` says when the person grabbed the window; `now` is the clock, in milliseconds. `isLeft` is asked before
 * every move, and once it says so the answer is `"left"` and the window stays as it is by then.
 */
export async function place(window, part, {byKey = false, keys, taken = () => false, isLeft = () => false, scale = 1, now = () => GLib.get_monotonic_time() / 1000} = {}) {
    const [x, y, width, height] = Array.isArray(part) && part.length === 4 && part.every(Number.isFinite) ? part : [];
    if (!(x >= 0 && y >= 0 && width >= 0.1 && height >= 0.1 && x + width <= 1 && y + height <= 1)) throw new Error('No such place');
    if (isLeft()) return 'left';
    const full = window.is_fullscreen(), flags = window.get_maximize_flags();
    if (full) {
        if (byKey) await keys([F11]);
        else window.unmake_fullscreen();
    }
    // Maximized, no window takes another size.
    if (flags) window.unmaximize();
    // The frame to go back to is the one the window returns to out of full screen or maximized, not the one it has in them:
    // read once the shell has undone them.
    if (full || flags) {
        await later(50);
        if (taken()) return 'taken';
        if (isLeft()) return 'left';
    }
    const before = window.get_frame_rect();
    const stays = why => {
        if (flags) window.set_maximize_flags(flags);
        else window.move_resize_frame(true, before.x, before.y, before.width, before.height);
        if (full) window.make_fullscreen();
        return why;
    };
    if (!window.allows_move() || !window.allows_resize()) return stays('refused');
    const there = spot(window, part), go = () => window.move_resize_frame(true, ...there);
    go();
    const began = now();
    for (let asked = began; now() < began + PLACED_MS;) {
        await later(16);
        if (taken()) return 'taken';
        if (isLeft()) return 'left';
        if (isOn(window, there, scale)) return true;
        // One that was maximized takes its old size first, and that comes after what was asked.
        if (now() - asked >= 100) { asked = now(); go(); }
    }
    return stays('timeout');
}

/** Where a window that refuses the size of the other stays: its own size, leaning on the edges of `part`. */
export const kept = (window, [x, y, width, height]) => {
    const area = window.get_work_area_current_monitor(), frame = window.get_frame_rect();
    const left = x <= 0 ? area.x : (x + width >= 1 ? area.x + area.width - frame.width : area.x + Math.floor((area.width - frame.width) / 2));
    const top = y <= 0 ? area.y : (y + height >= 1 ? area.y + area.height - frame.height : area.y + Math.floor((area.height - frame.height) / 2));
    return [left, top, frame.width, frame.height];
};

/**
 * Swaps windows: each `item` is `{window, to: [x, y, width, height], place: [x, y, width, height]}` where `to` is the other
 * window's frame and `place` is the fraction of the work area where one that keeps its own size leans. Both are told
 * first, before any wait: they move together. A window in full screen or maximized, or one that cannot move, is named
 * before anything moves. Returns true, `'taken'`, `'refused'`, or `{blocked: index, why: 'fullscreen'|'maximized'|'system'}`.
 */
export async function swap(items, {taken = () => false, isLeft = () => false, scale = () => 1, now = () => GLib.get_monotonic_time() / 1000} = {}) {
    const BOTH_MAXIMIZED = 3;
    for (let i = 0; i < items.length; i++) {
        const window = items[i].window;
        if (window.is_fullscreen()) return {blocked: i, why: 'fullScreen'};
        if (window.get_maximize_flags() === BOTH_MAXIMIZED) return {blocked: i, why: 'maximized'};
        if (!window.allows_move()) return {blocked: i, why: 'system'};
    }
    const originals = items.map(({window}) => ({window, frame: {...window.get_frame_rect()}}));
    // A window the person took in hand is theirs: put back only the others.
    const held = () => items.map((_, index) => taken(index));
    const restore = (grabbed = []) => {
        for (let i = 0; i < originals.length; i++) {
            if (grabbed[i]) continue;
            const {window, frame} = originals[i];
            window.move_resize_frame(true, frame.x, frame.y, frame.width, frame.height);
        }
    };
    // One direction maximized (Super+Arrow) is a half, not a maximized window: clear it as `place` does and go on.
    if (items.some(({window}) => {
        const flags = window.get_maximize_flags();
        return flags && flags !== BOTH_MAXIMIZED;
    })) {
        for (const {window} of items) {
            const flags = window.get_maximize_flags();
            if (flags && flags !== BOTH_MAXIMIZED) window.unmaximize();
        }
        await later(50);
        const grabbed = held();
        if (grabbed.some(Boolean) || isLeft()) { restore(grabbed); return 'taken'; }
    }
    const tell = (item, frame) => item.window.move_resize_frame(true, ...frame);
    for (const item of items) tell(item, item.to);
    const state = items.map(() => ({done: false, last: null, rested: 0, asked: now()}));
    const began = now();
    while (true) {
        const grabbed = held();
        if (grabbed.some(Boolean) || isLeft()) { restore(grabbed); return 'taken'; }
        let all = true;
        for (let i = 0; i < items.length; i++) {
            if (state[i].done) continue;
            const item = items[i], window = item.window, frame = window.get_frame_rect();
            const within = isOn(window, item.to, scale(window));
            if (within) { state[i].done = true; continue; }
            const fallback = kept(window, item.place);
            const onFallback = Math.abs(frame.x - fallback[0]) <= 2 && Math.abs(frame.y - fallback[1]) <= 2;
            const ownSize = Math.abs(frame.width - item.to[2]) > 4 || Math.abs(frame.height - item.to[3]) > 4;
            if (state[i].rested >= 2 && ownSize && onFallback) { state[i].done = true; continue; }
            all = false;
            state[i].rested = state[i].last && frame.x === state[i].last.x && frame.y === state[i].last.y
                && frame.width === state[i].last.width && frame.height === state[i].last.height ? state[i].rested + 1 : 0;
            state[i].last = frame;
            if (now() - state[i].asked >= 100) {
                state[i].asked = now();
                tell(item, ownSize ? fallback : item.to);
            }
        }
        if (all) return true;
        if (now() - began >= PLACED_MS) { restore(); return 'refused'; }
        await later(16);
    }
}

/** F11, the key that takes a browser out of full screen. Kept here so that the test needs no Clutter. */
export const F11 = 0xffc8;
