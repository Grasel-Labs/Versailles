// Tests of the way back to the version before (`back.js`), with a stand-in for the notices of the shell and for the question about the
// password. Usage: gjs -m scripts/tests/linux-back.js
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import System from 'system';

const here = Gio.File.new_for_uri(import.meta.url).get_parent().get_parent().get_parent();
const {WayBack, previous} = await import(here.resolve_relative_path('Resources/linux/versailles@versailles.dev/back.js').get_uri());

const root = GLib.dir_make_tmp('versailles-back-XXXXXX');
const programs = `${root}/programs/`, kept = `${root}/kept/`;
for (const folder of [programs, kept]) GLib.mkdir_with_parents(folder, 0o700);
const write = (path, text) => GLib.file_set_contents(path, `${text}\n`);
const asks = `${root}/asks`, query = `${root}/query`;
const script = (path, text) => {
    write(path, `#!/bin/sh\n${text}`);
    GLib.spawn_command_line_sync(`chmod 755 ${path}`);
};
/** What stands in for `dpkg-query`: how the package is on this computer. */
const system = said => script(query, said ? `echo "${said}"` : 'exit 1');
/** What stands in for `pkexec`: it writes down what it was asked, and ends with that code. */
const answers = code => script(asks, `echo "$@" > ${root}/asked\nexit ${code}`);

let shown = [];
const source = {addNotification: notice => shown.push(notice)};
const tray = {
    Urgency: {CRITICAL: 3}, getSystemSource: () => source,
    Notification: class {
        constructor(words) { Object.assign(this, words, {actions: []}); }
        addAction(label, act) { this.actions.push({label, act}); }
    },
};
let failed = 0;
const check = (what, isRight) => {
    print(`  ${isRight ? 'PASS' : 'FAIL'}: ${what}`);
    if (!isRight) failed = 1;
};
/** Openings that end, some of them after they were whole. */
const after = (loaded, openings) => {
    shown = [];
    const way = new WayBack(programs, loaded, tray, {kept, asks, query});
    for (const isWhole of openings) {
        way.began();
        if (isWhole) way.opened();
        way.left();
    }
    return shown.length;
};

write(`${programs}version.txt`, '1.0.1');
system('installed 1.0.1');
const copy = `${kept}previous-1.0.0.deb`;
write(copy, 'a package');
check('two openings that fall say nothing', after('1.0.1', [false, false]) === 0);
check('the third one offers the version before', after('1.0.1', [false, false, false]) === 1);
check('by its number, and with one button', shown[0].body.includes('1.0.0') && shown[0].title.includes('1.0.1') && shown[0].actions.length === 1
    && shown[0].actions[0].label.includes('1.0.0'));
check('not at each opening after that', after('1.0.1', [false, false, false, false, false]) === 1);
check('one that opened starts the count over', after('1.0.1', [false, false, true, false, false]) === 0);
check('nor when the app is used and closed', after('1.0.1', [true, true, true, true]) === 0);
check('nor before the person logs in again', after('1.0.0', [false, false, false]) === 0);
check('nor in a copy that no package brought', after(undefined, [false, false, false]) === 0);
GLib.unlink(copy);
check('nor with nothing to go back to', after('1.0.1', [false, false, false]) === 0);
GLib.file_set_contents(copy, '');
check('nor with an empty copy', after('1.0.1', [false, false, false]) === 0);
GLib.unlink(copy);
for (const name of ['previous-x; rm.deb', 'previous-1.0.0', 'previous-1.0.2.deb', 'previous-1.0.1.deb', 'refused']) write(`${kept}${name}`, 'a package');
check('nor with something else there', after('1.0.1', [false, false, false]) === 0);
check('the copy of the one that is here serves when it went in by half', previous('1.0.1', true, kept) === '1.0.1');
for (const version of ['0.9.9', '0.10.0', '1.0.0']) write(`${kept}previous-${version}.deb`, 'a package');
check('of several, the newest', previous('1.0.1', false, kept) === '1.0.0' && previous('1.0.0', false, kept) === '0.10.0');
check('and none for a version that is not one', previous(null, false, kept) === null && previous('1.0', false, kept) === null);

const wait = ms => new Promise(done => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => (done(), GLib.SOURCE_REMOVE)));
const click = async () => {
    after('1.0.1', [false, false, false]);
    const [notice] = shown.splice(0);
    return async () => {
        GLib.unlink(`${root}/asked`);
        notice.actions[0].act();
        for (let i = 0; i < 100 && !shown.length; i++) await wait(20);
        return new TextDecoder().decode(GLib.file_test(`${root}/asked`, GLib.FileTest.EXISTS) ? GLib.file_get_contents(`${root}/asked`)[1] : new Uint8Array()).trim();
    };
};
const told = new Set();
for (const [code, what] of [[0, 'back: it asks for a login'], [126, 'the person closed the password: it says nothing changed'], [127, 'the system did not allow it'],
    [13, 'another installer is at work'], [14, 'it did not go: the page is told'], [16, 'it stopped halfway'], [17, 'no room on the disk']]) {
    answers(code);
    const asked = await (await click())();
    check(what, shown.length === 1 && asked === `--disable-internal-agent ${programs}versailles-install back`);
    told.add(shown[0]?.title + shown[0]?.body);
}
check('each end in its own words', told.size === 7);

/** One opening, and the notice it brought. */
const opening = async () => {
    shown = [];
    new WayBack(programs, '1.0.1', tray, {kept, asks, query}).began();
    await wait(300);
    return shown.splice(0);
};
GLib.unlink(`${kept}previous-1.0.1.deb`);
check('with the package whole, an opening says nothing', (await opening()).length === 0);
system('');
check('nor when the system does not say how it is', (await opening()).length === 0);
for (const [state, what] of [['unpacked 1.0.1', 'a new one'], ['half-installed 1.0.1', 'one still being written'], ['half-configured 1.0.0', 'going back']]) {
    system(state);
    const notices = await opening();
    check(`what stopped in the middle is offered at the next opening: ${what}`, notices.length === 1 && notices[0].actions[0]?.label.includes('1.0.0'));
    answers(0);
    GLib.unlink(`${root}/asked`);
    notices[0]?.actions[0].act();
    await wait(300);
    check('and one click ends it', shown.length === 1 && GLib.file_test(`${root}/asked`, GLib.FileTest.EXISTS));
}
system('installed 1.0.1');
const late = await click();
GLib.unlink(copy);
check('no password is asked for a copy that went away', await late() === '' && shown.length === 1);
GLib.spawn_command_line_sync(`rm -rf ${kept}`);
system('unpacked 1.0.1');
check('nor is anything offered with no copy at all', (await opening()).length === 0);
GLib.spawn_command_line_sync(`rm -rf ${root}`);
System.exit(failed);
