// Where the pill hangs, how its corners turn and what the bar does with its words, worked out without a desktop.
import Gio from 'gi://Gio';
import Pango from 'gi://Pango';
import PangoCairo from 'gi://PangoCairo';
import {drawnFor} from '../../Resources/linux/versailles@versailles.dev/asked.js';
import {dress} from '../../Resources/linux/versailles@versailles.dev/letters.js';
import {smooth} from '../../Resources/linux/versailles@versailles.dev/look.js';
import {follow, inField, letters, marked, outside, room, spoken, units} from '../../Resources/linux/versailles@versailles.dev/marks.js';
import {CAPSULE, FIELD, MOST_WIDE, Motion, below, questionWidth} from '../../Resources/linux/versailles@versailles.dev/motion.js';

const check = (is, said) => { if (!is) throw new Error(said); };
// A screen of 1280 under a panel of 32, with the notice of GNOME in the middle of it.
const notice = {left: 390, top: 32, width: 500, height: 110}, at = change => below({...notice, ...change}, 640, 32);
check(32 + 36 + at({}) === 32 + 110 + 12, 'The pill hangs right under the notice');
check(at({height: 180}) === at({}) + 70, 'It goes lower for a notice that opens');
check(at({height: 0}) === 0, 'It stays where it was with no notice');
check(at({height: 10}) === 0, 'It never goes up');
check(at({left: 970, width: 300}) === 0, 'A notice beside it is left alone');
check(at({left: 900, width: 370}) > 0, 'One that reaches it is not');
check(at({top: 1112}) === 0 && at({top: -900}) === 0, 'Nor is one on another screen in the way');

// How long the question had been there as Enter was pressed. The Shell may hear the key long after.
check(drawnFor(10000, 11000, 11010) === 1000, 'A key heard at once counts from the first frame to itself');
check(drawnFor(10000, 10100, 11500) === 100, 'One pressed at once and heard after a stall of the Shell was not after the time to read');
check(drawnFor(10000, 9900, 11500) < 0, 'Nor was one pressed before the question was drawn');
check(drawnFor(null, 9900, 11500) < 0, 'Nor any before the first frame');
check(drawnFor(2 ** 32 * 3 - 200, 900, 2 ** 32 * 3 + 1000) === 1100, 'The time of a key starts over every 49 days');
check(drawnFor(10000, 0, 10100) <= 100, 'A key with no time of its own counts no longer than the clock says');

// The tags of the bar. What is written, with each tag in brackets: `[2]` stands on two blanks.
const written = said => {
    const tags = [];
    let text = '';
    for (const part of said.split(/(\[\d\])/)) {
        const stands = part.match(/^\[(\d)\]$/) ? room(Number(part[1])) : null;
        if (stands) tags.push({at: text.length, size: stands.length, name: `App${tags.length + 1}`});
        text += stands ?? part;
    }
    return {text, tags};
};
const {text, tags} = written('abre [2] e [3].'), [first, second] = tags;
const edit = (from, to, put, caret = from + put.length) => follow(text, text.slice(0, from) + put + text.slice(to), caret, tags);
const names = left => left.tags.map(({name}) => name).join();
const whole = left => left.tags.every(({at, size}) => left.text.slice(at, at + size) === room(size - 2));

let left = edit(0, 0, 'por favor ');
check(names(left) === 'App1,App2' && whole(left) && !left.cuts.length && left.caret === 10, 'Tags move with what is typed before them');
left = edit(first.at + first.size, first.at + first.size, '!');
check(names(left) === 'App1,App2' && whole(left) && left.text.includes('!'), 'What is typed against a tag leaves it whole');
left = edit(first.at + first.size - 1, first.at + first.size, '');
check(names(left) === 'App2' && whole(left) && left.text === written('abre  e [3].').text && left.caret === 5, 'Backspace takes the whole tag');
left = edit(first.at, first.at + 1, '');
check(names(left) === 'App2' && whole(left) && left.text === written('abre  e [3].').text && left.caret === 5, 'And so does Delete');
left = edit(first.at + 2, second.at + 2, 'x');
check(names(left) === '' && left.text === 'abre x.' && left.caret === 6, 'A selection takes every tag it touches');
left = edit(0, text.length, '');
check(names(left) === '' && left.text === '' && !left.cuts.length, 'Nothing is left of nothing');
left = edit(0, 0, `a${room(2)}\ufffc`);
check(names(left) === 'App1,App2' && whole(left) && left.text.startsWith('a\u00a0\u00a0abre') && left.caret === 3, 'A pasted tag is only letters');
const twins = written('[2][2]');
left = follow(twins.text, twins.text.slice(twins.tags[1].size), 0, twins.tags);
check(names(left) === 'App2' && whole(left), 'Of two tags that look the same, the one at the caret left');

check(outside(first.at + 1, first.at, tags) === first.at + first.size && outside(first.at + 3, first.at + first.size, tags) === first.at, 'The caret goes over a tag');
check(outside(first.at, 0, tags) === first.at && outside(2, 0, tags) === 2, 'And stays where there is none');

const read = marked(text, second.at + second.size, tags);
check(read.text === 'abre \ufffc e \ufffc.' && read.caret === 10, 'The program reads one mark for each');
check(marked(text, 3, tags).caret === 3 && inField(3, tags) === 3 && inField(9, tags) === second.at && inField(5, tags) === first.at, 'And its places are found in the field');
check(spoken(text, 0, text.length, tags) === 'abre @App1 e @App2.' && spoken(text, 0, first.at + 1, tags).startsWith('abre \u2063'), 'It is copied as a person reads it');
check(letters('a😀b', 3) === 2 && units('a😀b', 2) === 3 && units('a😀b', -1) === 4, 'A drawing is one letter for the field');

// The corners of the bar turn as those of the Mac: from further away than an arc, and through nearly the same middle.
const drawn = (width, height, radius) => {
    const points = [], put = (...all) => points.push(all.slice(-2)), arcs = [];
    smooth({newPath() {}, closePath() {}, moveTo: put, lineTo: put, curveTo: put, arc: (...all) => arcs.push(all)}, 0, 0, width, height, radius);
    return {points, arcs};
};
const bar = drawn(420, 116, 28);
check(!bar.arcs.length && bar.points.every(([x, y]) => x >= 0 && x <= 420 && y >= 0 && y <= 116), 'The path stays in its surface');
check([[420 - 42.8, 0], [420, 42.8], [420, 116 - 42.8], [420 - 42.8, 116], [42.8, 116], [0, 116 - 42.8], [0, 42.8], [42.8, 0]]
    .every(([x, y]) => bar.points.some(([a, b]) => Math.hypot(a - x, b - y) < 0.1)), 'It leaves each side where the Mac does');
check(bar.points.slice(0, -1).every(([x, y], i) => Math.hypot(bar.points[i + 1][0] - x, bar.points[i + 1][1] - y) < 420 - 85), 'It goes round without crossing itself');
check(drawn(350, 56, 28).arcs.length === 4, 'The pill has no room for them, and is two half circles');

// The Mac's editor is 368 wide, and leaves 2 at each side of the words (`lineFragmentPadding`).
const [, style] = Gio.File.new_for_uri(import.meta.url).resolve_relative_path('../../../Resources/linux/versailles@versailles.dev/stylesheet.css').load_contents(null);
const side = Number(new TextDecoder().decode(style).match(/^\.versailles-entry[^{]*\{[^}]*padding: \d+px (\d+)px/m)[1]);
check(FIELD.width - 2 - 2 * side === 368 - 2 * 2, 'Long words go on in the next line where they do on the Mac');

// The line under a question is whole, at its own size, in the pill as wide as it makes it. The words are the ones of `AnswerSetAside`,
// `SpokenMessages` and `ui.js`, with the words “sim” and “yes” and the widest shortcut of Linux. Measured with the face of the pill.
const pill = PangoCairo.FontMap.get_default().create_context();
const measure = (text, size, weight) => {
    const layout = Pango.Layout.new(pill), font = Pango.FontDescription.from_string('Adwaita Sans');
    font.set_absolute_size(size * Pango.SCALE);
    font.set_weight(weight);
    layout.set_font_description(font);
    layout.set_text(text, -1);
    return layout.get_pixel_size()[0];
};
const LINES = [
    'Isso saiu do computador. Diga você: “sim”', 'Ouvi antes da pergunta. Diga de novo: “sim”', 'Não ouvi o começo. Diga de novo: “sim”',
    'Ouvi outra fala junto. Diga de novo: “sim”', 'Ouvi. Para confirmar, diga “sim”', 'Havia som tocando. Diga de novo: “sim”',
    'Silencie o som e diga “sim”, ou clique', 'Silencie a chamada e diga “sim”, ou clique', 'Não sei se há som tocando. Diga “sim” ou clique',
    'Clique no botão ou segure Ctrl+Alt+Espaço e diga “sim”', 'Para isto, clique no botão', 'Diga “sim” ou “cancelar”',
    'Segure Ctrl+Alt+Espaço e diga “sim”', 'Para confirmar, clique no botão', 'Clique ou responda “sim” na barra',
    'That came from the computer. Say “yes” yourself', 'I heard that too early. Say again: “yes”', 'I missed the beginning. Say again: “yes”',
    'I heard more than that. Say again: “yes”', 'I heard you. To confirm, say “yes”', 'Sound was playing. Say again: “yes”',
    'Mute the sound and say “yes”, or click', 'Mute the call and say “yes”, or click', 'I can\'t tell if sound is playing. Say “yes” or click',
    'Click the button, or hold Ctrl+Alt+Space and say “yes”', 'For this one, click the button', 'Say “yes” or “cancel”',
    'Hold Ctrl+Alt+Space and say “yes”', 'To confirm, click the button', 'Click, or answer “yes” in the bar',
];
const BUTTONS = 200, LEAST = 360;
for (const title of ['Enviar?', 'Posso apagar?', 'Apagar o arquivo?', 'Apagar a pasta Documentos e os 1.200 arquivos que tem dentro?']) {
    const wide = measure(title, 15, Pango.Weight.SEMIBOLD);
    for (const line of LINES) {
        // As the pill does: no wider than `MOST_WIDE`, and a long title is scrolled, not the line under it.
        const pillWide = Math.min(MOST_WIDE, questionWidth(wide, measure(line, 12, Pango.Weight.NORMAL), BUTTONS, LEAST));
        const roomForLine = pillWide - 58 - 20 - BUTTONS;
        check(roomForLine >= measure(line, 12, Pango.Weight.NORMAL), `Cut under “${title}”: ${line}`);
    }
}

// A line that widens the pill takes its buttons with the edges, and neither may take a press on its way there. The code of the
// pill and of who asks is read without a desktop: without the imports, and with the little these methods use of GNOME.
const load = (name, given) => {
    const file = Gio.File.new_for_uri(import.meta.url).resolve_relative_path(`../../../Resources/linux/versailles@versailles.dev/${name}`);
    const source = new TextDecoder().decode(file.load_contents(null)[1]).replace(/^import .*$/gm, '').replace(/^export /gm, '');
    const classes = [...source.matchAll(/^class (\w+)/gm)].map(([, named]) => named);
    return new Function(...Object.keys(given), `${source}\nreturn {${classes}};`)(...Object.values(given));
};
const St = {Settings: {get: () => ({enable_animations: true})}};
const Clutter = {EventType: {}};
const {Pill} = load('pill.js', {St, Pango, CAPSULE, Motion, GLib: {get_monotonic_time: () => 0}});
// Time still changes the bars between two identical microphone samples.
let ticking = false, paints = 0;
const listening = Object.assign(Object.create(Pill.prototype), {
    _face: {state: 'listening'}, _motion: {reduced: false}, answer: {isOn: false},
    _mark: {queue_repaint() { paints++; }}, _voice: {start() { ticking = true; }, stop() { ticking = false; }},
});
listening.setLevel(0.6);
check(ticking, 'The meter moves between samples');
for (const hz of [60, 120]) {
    paints = 0;
    for (let i = 0; i < hz; i++) listening._paintVoice(hz + i / hz);
    check(paints === 60, 'The voice draws sixty frames on either screen');
}
listening.setLevel(0);
check(!ticking, 'Silence stops the meter');
const atRest = paints;
listening.setLevel(0);
listening._paintVoice(123);
check(paints === atRest, 'Silence ignores repeated zeroes and a queued frame');
listening._motion.reduced = true;
listening.setLevel(0.6);
check(!ticking, 'Reduced motion only repaints on a new level');
const still = paints;
listening.setLevel(0.6);
listening._paintVoice(124);
check(paints === still, 'A steady reduced-motion level needs no repaint');
listening._motion = null;
listening.setLevel(0.6);
listening._paintVoice(125);
check(paints === still, 'A hidden meter ignores a queued frame');
check(!ticking, 'A late sample cannot restart a hidden meter');

// A long stream still fades its last words, even after the earlier ones have settled.
const {Answer} = load('answer.js', {
    CAPSULE, Spring: {LASTS: 0.4}, GLib: {get_monotonic_time: () => 0},
    Cogl: {Color: class {}}, ease: x => Math.min(1, x),
    Pango: {
        SCALE: 1024, AttrList: class extends Array { insert(item) { this.push(item); } },
        attr_line_height_new_absolute: () => ({}), attr_foreground_new: () => ({}), attr_foreground_alpha_new: () => ({}),
    },
});
const stream = Object.assign(Object.create(Answer.prototype), {
    _written: '', _arrivals: [], _begin: 0, movingUntil: 0, _scroll: {vadjustment: {}},
    _lay() {}, _widest: 120, _rows: [], _width: {move() {}}, _height: {move() {}},
    button: {set() {}, set_position() {}, set_size() {}},
});
for (let n = 1; n <= 150; n++) stream.write(n / 30, 'fala'.repeat(n), n === 150);
check(stream._arrivals.length <= 8 && stream._arrivals[0].at <= 4.8, 'The visible prefix needs one boundary');
check(stream._arrivals.at(-1).end === 600 && stream._arrivals.at(-1).at === 5, 'The last word still fades');
stream.write(6, 'Outra', true);
check(stream._arrivals.length === 1 && stream._arrivals[0].end === 5, 'Replacement starts a fresh answer');

check(!stream.write(7, 'Outra', true) && stream.movingUntil < 7, 'Repeating the same answer starts no new animation');

// Pango indexes UTF-8 bytes, including the newline added between the trimmed lines.
const ink = Object.assign(Object.create(Answer.prototype), {
    _typeset: () => ({layout: {get_line_count: () => 2, get_line_readonly: i => [
        {start_index: 0, length: 2}, {start_index: 3, length: 4},
    ][i]}, size: [30]}),
    _room: 400, _font() {}, _scroll: {set() {}}, _colours: {text: [1, 1, 1]},
    _arrivals: [{end: 2, at: -1}, {end: 4, at: 0}],
    _text: {get_resource_scale: () => 1, set_attributes(items) { this.items = items; }},
});
ink._lay('á\n🙂', false);
Object.defineProperty(ink._text, 'text', {get() { throw new Error('A fade must not read the full label'); }});
ink._ink(0.1);
check(ink._text.items[0].end_index === 7, 'The line height covers every byte');
check(ink._text.items[2].start_index === 3 && ink._text.items[2].end_index === 7, 'Only the emoji fades');

const {Interface} = load('ui.js', {Clutter});
const button = () => ({reactive: true, isDown: true, fake_release() { this.isDown = false; }});
const buttons = {deny: button(), approve: button()};
let width = 360, offered = 0;
const asked = Object.assign(Object.create(Pill.prototype), {
    _buttons: buttons, _areButtonsIn: true, _face: {kind: 'question'}, _detail: {clutter_text: {}},
    _motion: new Motion({start: 0, fromWidth: width, toWidth: width}), _measure: () => ({width, height: CAPSULE}),
    _dress() {}, _go() {}, _lay() {},
});
const timers = new Map();
const interface_ = Object.assign(Object.create(Interface.prototype), {
    _question: 'q', _pill: asked, _hand: {}, _after: (name, ms, work) => timers.set(name, {ms, work}), _offerSoon: () => offered++,
});
const both = test => Object.values(buttons).every(test);
width = 460;
interface_.setHint('Ouvi. Para confirmar, diga “sim”');
check(both(one => !one.reactive), 'Neither button takes a press while the pill widens');
check(both(one => !one.isDown) && !interface_._hand, 'A press that began before it widened is let go of');
check(timers.get('answers')?.ms === 850, 'They wait as long as they took to appear');
timers.get('answers').work();
check(both(one => one.reactive), 'Then both take a press again');
interface_.setHint('Ouvi. Para confirmar, diga “sim”');
check(both(one => one.reactive), 'A line that moves nothing holds nothing');
width = 520;
interface_.setInvitation('Segure Ctrl+Alt+Espaço e diga “sim”');
check(both(one => !one.reactive), 'An invitation that widens the pill holds them too');
width = 600;
asked._areButtonsIn = false;
interface_.setHint('Clique no botão ou segure Ctrl+Alt+Espaço e diga “sim”');
check(offered === 1, 'Buttons not yet there wait their whole time from when the pill widened');

// The letters of the pill: all that is in it has them, now or later, and nothing else of the desktop does.
const desktop = PangoCairo.FontMap.new(), file = Gio.File.new_for_uri(import.meta.url).resolve_relative_path('../../../Resources/linux/AdwaitaSans-Regular.ttf');
const actor = (...children) => {
    const context = desktop.create_context(), told = [];
    return {
        get_pango_context: () => context, get_children: () => children, connect: (_name, work) => told.push(work),
        add_child(child) { children.push(child); told.forEach(work => work(this, child)); },
    };
};
const face = one => {
    const context = one.get_pango_context(), asked = Pango.FontDescription.from_string('Adwaita Sans 11');
    return context.get_font_map().load_font(context, asked).describe().get_family();
};
// Where the desktop has the face too, which list each one looks in still tells them apart.
const isOurs = one => one.get_pango_context().get_font_map() !== desktop && face(one) === 'Adwaita Sans';
const plain = actor(actor());
dress(plain, '/nowhere/at/all.ttf');
check(plain.get_pango_context().get_font_map() === desktop, 'With no file, the pill keeps the letters of the desktop');
const before = desktop.list_families().length, label = actor(), layer = actor(actor(label)), late = actor(actor());
dress(layer, file.get_path());
check([layer, layer.get_children()[0], label].every(isOurs), 'What is in the pill has its letters');
layer.add_child(late);
check([late, late.get_children()[0]].every(isOurs), 'So does what comes later');
check(desktop.list_families().length === before && plain.get_pango_context().get_font_map() === desktop, 'The desktop has no face more than it had');
const again = actor();
dress(again, file.get_path());
check(again.get_pango_context().get_font_map() === layer.get_pango_context().get_font_map(), 'Turned off and on, the face is not read again');
