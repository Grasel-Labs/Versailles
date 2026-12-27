// The arrow that shows where Versailles is about to act, and the mark around what it acts on: the Mac's own (`AzougueCursor.swift`,
// `TargetMark` and `PointerTravel`), with its values. Only a drawing: nothing the program does waits for it, but for the short time
// it gives the arrow to get there.
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GObject from 'gi://GObject';
import Graphene from 'gi://Graphene';
import St from 'gi://St';
import Cairo from 'cairo';

const {EASE_IN_OUT, CUBIC_BEZIER} = Clutter.AnimationMode;
// The pictures are squares of this side, with the tip of the arrow in the middle: it stays on the spot however they turn or grow.
const SIDE = 120;
// 90 ms for a hop, growing with the distance, and an even pace.
const TRAVEL = {least: 90, perPoint: 0.12, most: 200, pace: [0.22, 0, 0.78, 1]};
// It leans to the side it goes to, most at 40% of the way, and is straight again as it arrives. In degrees.
const LEAN = {by: -0.06 * 180 / Math.PI, most: 0.4};
const PULSE_MS = 200, PULSE_FROM = 0.2, STILL_PULSE_MS = 120;
const LAND_MS = 100;
const FLOAT = {by: -2, ms: 2000}, BLINK = {to: 0.35, ms: 550};
// Of the mark: how far it stays from the edge of the window, and how much of the target has to be in sight.
const MARK = {inset: 10, least: 4, inSight: 0.1, pulseTo: 0.45, pulseMs: 400};
// Its line and what glows around it, on both sides: each shadow is of all that is above it.
const LINE = {width: 2, radius: 8, veil: 0.23, outside: 8, inside: 20};
const WHITE = [1, 1, 1], REFLECTION = [0x65 / 255, 0xf3 / 255, 1], SHADOWS = [[[0x11 / 255, 0x62 / 255, 1], 3], [REFLECTION, 5]];

const isStill = () => !St.Settings.get().enable_animations;

/** From one value to another; after `delay`, whatever moved it meanwhile. */
function animate(actor, property, [from, to], ms, {mode = EASE_IN_OUT, pace, delay = 0, repeats, done} = {}) {
    const type = actor.find_property(property)?.value_type ?? GObject.TYPE_DOUBLE, name = delay ? `${property}-later` : property;
    const change = new Clutter.PropertyTransition({property_name: property, duration: ms, delay, progress_mode: mode, interval: new Clutter.Interval({value_type: type})});
    change.set_from(from);
    change.set_to(to);
    if (pace) change.set_cubic_bezier_progress(new Graphene.Point({x: pace[0], y: pace[1]}), new Graphene.Point({x: pace[2], y: pace[3]}));
    if (repeats) change.set({repeat_count: -1, auto_reverse: true});
    change.remove_on_complete = !repeats;
    actor.remove_transition(name);
    if (!delay) actor.set_property(property, from);
    if (done) change.connect('stopped', (_c, isWhole) => { if (isWhole) done(); });
    actor.add_transition(name, change);
}

export class Cursor {
    /** `folder`: where its pictures are. */
    constructor(parent, folder) {
        this._sprite = new Clutter.Actor({width: SIDE, height: SIDE, visible: false});
        const middle = new Graphene.Point({x: 0.5, y: 0.5});
        [this._ring, this._arrow, this._caret] = ['ring', 'arrow', 'caret'].map(name => {
            const part = new St.Icon({gicon: Gio.icon_new_for_string(`${folder}/cursor-${name}.svg`), icon_size: SIDE, pivot_point: middle});
            this._sprite.add_child(part);
            return part;
        });
        parent.add_child(this._sprite);
        this._rest();
    }

    get isVisible() { return this._sprite.visible; }

    /** Where the tip is now, on its way or not. */
    get tip() { return [this._sprite.x + SIDE / 2, this._sprite.y + SIDE / 2]; }

    /** Goes there from where it is, or from the person's own pointer. How many ms it takes. */
    travelTo(x, y) {
        const [fromX, fromY] = this.isVisible ? this.tip : global.get_pointer(), way = Math.hypot(x - fromX, y - fromY);
        const wasFloating = this._arrow.translation_y;
        this._rest();
        this._sprite.show();
        // A click on the same spot is no trip.
        if (isStill() || way === 0) {
            this._put(x, y);
            if (!isStill()) this._land(wasFloating, () => this._float());
            return 0;
        }
        const {least, perPoint, most, pace} = TRAVEL, ms = Math.min(most, Math.round(least + way * perPoint));
        animate(this._sprite, 'x', [fromX - SIDE / 2, x - SIDE / 2], ms, {mode: CUBIC_BEZIER, pace});
        animate(this._sprite, 'y', [fromY - SIDE / 2, y - SIDE / 2], ms, {mode: CUBIC_BEZIER, pace, done: () => this._float()});
        const lean = LEAN.by * (x - fromX) / way, half = Math.round(ms * LEAN.most);
        animate(this._arrow, 'rotation-angle-z', [0, lean], half);
        animate(this._arrow, 'rotation-angle-z', [lean, 0], ms - half, {delay: half});
        return ms;
    }

    /** The ring, as it arrives. */
    click() {
        if (!this.isVisible || this._caret.visible) return;
        const height = this._arrow.translation_y, still = isStill();
        this._stay();
        this._arrow.remove_all_transitions();
        this._arrow.rotation_angle_z = 0;
        this._ring.set({visible: true, opacity: 255});
        this._ring.set_scale(1, 1);
        this._land(height);
        if (!still) for (const [property, values] of [['scale-x', [PULSE_FROM, 1]], ['scale-y', [PULSE_FROM, 1]]]) animate(this._ring, property, values, PULSE_MS);
        // Without movement it is seen whole, for less time.
        animate(this._ring, 'opacity', still ? [255, 255] : [255, 0], still ? STILL_PULSE_MS : PULSE_MS, {done: () => this._pulsed()});
    }

    /** Beside the arrow, which appears there when it was nowhere. */
    type(x, y) {
        if (!this.isVisible) {
            if (x === undefined) return;
            this._rest();
            this._put(x, y);
            this._sprite.show();
        }
        // Of a click before: the ring goes to its end, and the arrow stays.
        this._isLeaving = false;
        this._arrow.remove_transition('translation-y');
        this._arrow.translation_y = 0;
        this._caret.show();
        if (!isStill()) animate(this._caret, 'opacity', [255, Math.round(255 * BLINK.to)], BLINK.ms, {repeats: true});
    }

    /** A ring that is still opening is seen to its end, unless the arrow goes somewhere else first. */
    leave() {
        if (this._ring.visible) this._isLeaving = true;
        else this.hide();
    }

    hide() {
        this._rest();
        this._sprite.hide();
    }

    _pulsed() {
        this._ring.hide();
        if (this._isLeaving) this.hide();
        else if (!this._caret.visible && !isStill()) this._float();
    }

    _land(height, done) {
        if (height && !isStill()) animate(this._arrow, 'translation-y', [height, 0], LAND_MS, {done});
        else {
            this._arrow.translation_y = 0;
            done?.();
        }
    }

    _float() {
        // Typing can start during the trip. The trip still lands, but the arrow stays beside the caret.
        if (!this._caret.visible) animate(this._arrow, 'translation-y', [0, FLOAT.by], FLOAT.ms, {repeats: true});
    }

    _put(x, y) { this._sprite.set_position(x - SIDE / 2, y - SIDE / 2); }

    /** Where it was going, at once. */
    _stay() {
        for (const property of ['x', 'y']) {
            const goal = this._sprite.get_transition(property)?.interval.peek_final_value();
            this._sprite.remove_transition(property);
            if (goal !== undefined) this._sprite[property] = goal;
        }
    }

    _rest() {
        this._isLeaving = false;
        for (const actor of [this._sprite, this._arrow, this._ring, this._caret]) actor.remove_all_transitions();
        this._arrow.set({translation_y: 0, rotation_angle_z: 0});
        this._ring.hide();
        this._caret.hide();
    }
}

/** The part of `target` in sight in the window in front, or null when too little of it is. All in points of the screen. */
export function partInSight(target, window, screens) {
    const meet = (a, b) => {
        const x = Math.max(a.x, b.x), y = Math.max(a.y, b.y);
        return {x, y, width: Math.min(a.x + a.width, b.x + b.width) - x, height: Math.min(a.y + a.height, b.y + b.height) - y};
    };
    const area = box => Math.max(0, box.width) * Math.max(0, box.height);
    const [region] = screens.map(screen => meet(window, screen)).sort((a, b) => area(meet(target, b)) - area(meet(target, a)));
    if (!region || region.width <= 2 * MARK.inset || region.height <= 2 * MARK.inset) return null;
    if (area(meet(target, region)) < area(target) * MARK.inSight) return null;
    const {x, y, width, height} = region, inset = MARK.inset;
    const part = meet(target, {x: x + inset, y: y + inset, width: width - 2 * inset, height: height - 2 * inset});
    return part.width >= MARK.least && part.height >= MARK.least ? part : null;
}

/** The colours across the line of the mark, one for each point from the outside in. The last is the one of all that is further in. */
function colours(veil) {
    const steps = 2 * (LINE.outside + LINE.inside), over = ([r, g, b, a], [R, G, B, A]) => [r + R * (1 - a), g + G * (1 - a), b + B * (1 - a), a + A * (1 - a)];
    const paint = (colour, alpha) => [...colour.map(part => part * alpha), alpha];
    // Further out and further in than what is drawn, so that the shadows have all they come from.
    let across = Array.from({length: 2 * steps}, (_, i) => i < steps ? paint(WHITE, 0) : i < steps + LINE.width ? paint(WHITE, 1) : paint(REFLECTION, veil));
    for (const [colour, spread] of SHADOWS) {
        const near = Array.from({length: steps}, (_, i) => Math.exp(-((i / spread) ** 2) / 2));
        const all = near.reduce((sum, part) => sum + 2 * part, -near[0]);
        const alphas = across.map(part => part[3]);
        across = across.map((part, i) => over(part, paint(colour, near.reduce((sum, share, away) =>
            sum + share * (away ? (alphas[i - away] ?? 0) + (alphas[i + away] ?? veil) : alphas[i]), 0) / all)));
    }
    return across.slice(steps - LINE.outside, steps + LINE.inside);
}

export class TargetMark {
    constructor(parent) {
        this._box = new St.DrawingArea({visible: false});
        this._box.connect('repaint', () => this._draw());
        parent.add_child(this._box);
    }

    _draw() {
        const context = this._box.get_context(), {width, height} = this._box, across = colours(this._hasVeil ? LINE.veil : 0);
        context.setOperator(Cairo.Operator.SOURCE);
        const paint = ([r, g, b, a]) => context.setSourceRGBA(r / (a || 1), g / (a || 1), b / (a || 1), a);
        if (this._hasVeil) {
            paint(across.at(-1));
            context.rectangle(LINE.outside + LINE.radius, LINE.outside + LINE.radius, width - 2 * (LINE.outside + LINE.radius), height - 2 * (LINE.outside + LINE.radius));
            context.fill();
        }
        // From the outside in, each twice as wide as what is seen of it: the next one covers the rest, and no seam is left between them.
        context.setLineWidth(2);
        for (const [i, colour] of across.entries()) {
            const edge = i + 1, [w, h] = [width - 2 * edge, height - 2 * edge], corner = Math.max(0, Math.min(LINE.outside + LINE.radius - edge, w / 2, h / 2));
            if (w <= 0 || h <= 0) break;
            context.newPath();
            for (const [x, y, turn] of [[w - corner, corner, -1], [w - corner, h - corner, 0], [corner, h - corner, 1], [corner, corner, 2]])
                context.arc(edge + x, edge + y, corner, turn * Math.PI / 2, (turn + 1) * Math.PI / 2);
            context.closePath();
            paint(colour);
            context.stroke();
        }
        context.$dispose();
    }

    /** `style`: 0 the line, 1 with a veil, 2 one slow blink. */
    show(target, style) {
        this.hide();
        // The first window over that place of the program in front, never one behind it of another.
        const display = global.display, pid = display.focus_window?.get_pid();
        const window = global.get_window_actors().reverse().map(actor => actor.meta_window)
            .filter(w => w.get_pid() === pid && w.showing_on_its_workspace()).map(w => w.get_frame_rect()).find(frame => partInSight(target, frame, [frame]));
        const screens = Array.from({length: display.get_n_monitors()}, (_, i) => display.get_monitor_geometry(i));
        const part = window && target.width > 0 && target.height > 0 && partInSight(target, window, screens);
        if (!part) return;
        this._hasVeil = style === 1;
        const {x, y, width, height} = part, around = LINE.outside;
        this._box.set({x: x - around, y: y - around, width: width + 2 * around, height: height + 2 * around, opacity: 255, visible: true});
        this._box.queue_repaint();
        if (style !== 2 || isStill()) return;
        const low = Math.round(255 * MARK.pulseTo);
        animate(this._box, 'opacity', [255, low], MARK.pulseMs, {done: () => animate(this._box, 'opacity', [low, 255], MARK.pulseMs)});
    }

    hide() {
        this._box.remove_all_transitions();
        this._box.hide();
    }
}
