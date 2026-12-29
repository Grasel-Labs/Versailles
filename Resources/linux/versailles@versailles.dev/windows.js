// The windows, as `GnomeShell.swift` reads them, and what happens to them while a program wants to know.
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Mtk from 'gi://Mtk';
import Shell from 'gi://Shell';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

export const box = r => [r.x, r.y, r.width, r.height];
// A window that is dragged or drawn anew says so many times in a row: once in a while is enough.
const CHANGES_MS = 50;
// The shell does not tell when a field begins or ceases to take text.
const FIELD_MS = 30;
// How long what the windows drew is remembered, and in how many parts at most each time.
const DRAWN_MS = 2500, DRAWN_PARTS = 12;
// A change that no screen drew by then is in a window that does not show.
const UNSEEN_MS = 200;
// Only both directions together are maximized; one direction is a half snapped by Super+Arrow.
const BOTH_MAXIMIZED = 3;

const rectangle = (x, y, width, height) => new Mtk.Rectangle({x, y, width, height});

/** The rectangles of a region inside `width` by `height`. It is only asked what it overlaps: its own ways to give one back do not work from
 *  here, and end the shell with the whole session. */
function partsOf(region, width, height) {
    const overlap = (x, y, w, h) => region.contains_rectangle(rectangle(x, y, w, h));
    const {OUT, IN} = Mtk.RegionOverlap;
    /** The largest from 1 to `most` for which it holds, as it does for all the smaller ones. 0 for none. */
    const largest = (most, holds) => {
        let low = 0, high = most;
        while (low < high) {
            const middle = Math.ceil((low + high) / 2);
            if (holds(middle)) low = middle;
            else high = middle - 1;
        }
        return low;
    };
    const parts = [];
    region = region.copy();
    while (!region.is_empty()) {
        const y = largest(height, n => overlap(0, 0, width, n) === OUT);
        if (y === height) break;
        if (parts.length === DRAWN_PARTS - 1) { parts.push([0, y, width, height - y]); break; }
        const x = largest(width, n => overlap(0, y, n, 1) === OUT);
        const w = largest(width - x, n => overlap(x, y, n, 1) === IN);
        const h = largest(height - y, n => overlap(x, y, w, n) === IN);
        parts.push([x, y, w, h]);
        region.subtract_rectangle(rectangle(x, y, w, h));
    }
    return parts;
}

export function describe(actor) {
    const w = actor.meta_window;
    return {
        id: w.get_id(), pid: w.get_pid(), title: w.get_title() ?? '', kind: w.get_window_type(),
        app: Shell.WindowTracker.get_default().get_window_app(w)?.get_id() ?? null, wmClass: w.get_wm_class() ?? null,
        frame: box(w.get_frame_rect()), surface: box(w.get_buffer_rect()), focused: w.has_focus(), x11: w.get_client_type() === Meta.WindowClientType.X11,
        fullscreen: w.is_fullscreen(), maximized: w.get_maximize_flags() === BOTH_MAXIMIZED,
        shown: actor.visible && !w.minimized && w.showing_on_its_workspace()
            && w.located_on_workspace(global.workspace_manager.get_active_workspace()),
    };
}

/** Knows what the windows drew in the last moments, and when, until it is destroyed. */
export class Drawings {
    constructor() {
        // Each with when the first and the last change in it were made: a picture may fall between the two.
        this._drawn = [];
        // The changes of a moment ago, and when each screen was last drawn: each goes at its own pace.
        this._damages = [];
        this._screens = new Map();
        this._since = GLib.get_monotonic_time();
        for (const actor of global.get_window_actors()) this._listen(actor);
        global.display.connectObject('window-created', (_d, window) => {
            const actor = window.get_compositor_private();
            if (actor) this._listen(actor);
        }, this);
        global.stage.connectObject('paint-view', (_stage, screen, clip) => this._painted(screen, clip), this);
    }

    destroy() {
        global.stage.disconnectObject(this);
        global.display.disconnectObject(this);
        for (const actor of global.get_window_actors()) actor.disconnectObject(this);
    }

    _listen(actor) {
        actor.connectObject('damaged', () => {
            const now = GLib.get_monotonic_time();
            this._damages = this._damages.filter(at => at > now - UNSEEN_MS * 1000);
            this._damages.push(now);
        }, this);
    }

    /** The changes since `then` that may still be drawn. */
    _damagesSince(then) {
        then = Math.max(then, GLib.get_monotonic_time() - UNSEEN_MS * 1000);
        return this._damages.filter(at => at > then);
    }

    _painted(screen, clip) {
        const now = GLib.get_monotonic_time(), damages = this._damagesSince(this._screens.get(screen) ?? 0);
        this._screens.set(screen, now);
        // What the shell alone draws, as the pill, is not of the windows.
        if (!damages.length) return;
        // A video draws in the same place every time.
        if (!clip) this._parts = [[0, 0, global.stage.width, global.stage.height]];
        else if (!this._clip?.equal(clip)) this._parts = partsOf(clip, global.stage.width, global.stage.height);
        this._clip = clip?.copy();
        this._drawn.push({first: damages[0], last: damages.at(-1), parts: this._parts});
        while (this._drawn[0].last < now - DRAWN_MS * 1000) this._since = this._drawn.shift().last;
    }

    /** Since when it is known, what came in it, and when what is still to be drawn began to change. */
    get told() {
        const inUse = [...this._screens.values()].filter(at => at > GLib.get_monotonic_time() - 1000000);
        return {since: this._since, drawn: this._drawn, coming: this._damagesSince(inUse.length ? Math.min(...inUse) : 0)[0] ?? null};
    }
}

/** Tells of the windows that open, change and close, and of the one that has the keyboard, until it is destroyed. */
export class WindowNews {
    /** @param {(kind: string, details: object) => void} tell */
    constructor(tell) {
        this._tell = tell;
        this._changes = new Map();
        // Not drawn yet: before that there is nothing to see, nor a place where it is, and nothing is told of it.
        this._coming = new Set();
        for (const actor of global.get_window_actors()) this._follow(actor.meta_window);
        global.display.connectObject('window-created', (_d, window) => {
            this._follow(window);
            const actor = window.get_compositor_private();
            if (!actor) return;
            this._coming.add(window);
            actor.connectObject('first-frame', () => {
                if (!this._coming.delete(window)) return;
                this._tell('window', {change: 'opened', id: window.get_id(), window: describe(actor)});
                if (window.has_focus()) this._tellFocus();
            }, this);
        }, 'notify::focus-window', () => this._tellFocus(), this);
        global.workspace_manager.connectObject('active-workspace-changed', () => {
            for (const actor of global.get_window_actors()) this._changed(actor.meta_window);
        }, this);
        this._tellFocus();
        this._field = GLib.timeout_add(GLib.PRIORITY_DEFAULT, FIELD_MS, () => {
            if (this._takesText !== !!Main.inputMethod.currentFocus) this._tellFocus();
            return GLib.SOURCE_CONTINUE;
        });
    }

    destroy() {
        GLib.source_remove(this._field);
        for (const change of this._changes.values()) GLib.source_remove(change);
        this._changes.clear();
        global.display.disconnectObject(this);
        global.workspace_manager.disconnectObject(this);
        for (const actor of global.get_window_actors()) {
            actor.disconnectObject(this);
            actor.meta_window.disconnectObject(this);
        }
    }

    _follow(window) {
        const id = window.get_id(), changed = () => this._changed(window);
        window.connectObject('notify::title', changed, 'position-changed', changed, 'size-changed', changed, 'notify::minimized', changed, 'workspace-changed', changed,
            'unmanaged', () => {
                window.disconnectObject(this);
                this._forget(window);
                if (!this._coming.delete(window)) this._tell('window', {change: 'closed', id});
            }, this);
    }

    _forget(window) {
        if (this._changes.has(window)) GLib.source_remove(this._changes.get(window));
        this._changes.delete(window);
    }

    _changed(window) {
        if (this._changes.has(window) || this._coming.has(window)) return;
        this._changes.set(window, GLib.timeout_add(GLib.PRIORITY_DEFAULT, CHANGES_MS, () => {
            this._changes.delete(window);
            const actor = window.get_compositor_private();
            if (actor) this._tell('window', {change: 'changed', id: window.get_id(), window: describe(actor)});
            return GLib.SOURCE_REMOVE;
        }));
    }

    _tellFocus() {
        // Told once it is known which window that is.
        if (this._coming.has(global.display.focus_window)) return;
        this._takesText = !!Main.inputMethod.currentFocus;
        this._tell('focus', {id: global.display.focus_window?.get_id() ?? null, takesText: this._takesText});
    }
}
