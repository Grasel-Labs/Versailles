// "Go back to the previous version", in the menu of the icon. A program of its own: it needs neither Versailles nor its extension,
// which may be what does not open. It looks for the copy, asks, and shows how it ended.
import Adw from 'gi://Adw?version=1';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {copyOf, gone, goBack, installed, previous, says} from './back.js';

const programs = `${GLib.path_get_dirname(GLib.filename_from_uri(import.meta.url)[0])}/`;

async function find() {
    const {here, isHalf} = await installed(), version = previous(here, isHalf);
    if (!version) return null;
    // Opened, and not only there: the password is for one that serves.
    try {
        const reading = Gio.Subprocess.new(['/usr/bin/dpkg-deb', '--contents', copyOf(version)], Gio.SubprocessFlags.STDOUT_SILENCE | Gio.SubprocessFlags.STDERR_SILENCE);
        await new Promise(done => reading.wait_async(null, done));
        return reading.get_if_exited() && reading.get_exit_status() === 0 ? {here, version} : null;
    } catch {
        return null;
    }
}

const app = new Adw.Application({application_id: 'dev.versailles.Versailles.WayBack'});
const show = ([heading, body], action, act) => {
    const dialog = new Adw.AlertDialog({heading, body, close_response: 'close'});
    dialog.add_response('close', action ? says('Cancelar', 'Cancel') : says('Fechar', 'Close'));
    if (action) dialog.add_response('act', action);
    dialog.connect('response', (_dialog, chosen) => chosen === 'act' ? act() : app.quit());
    dialog.present(null);
};
app.connect('activate', async () => {
    // Asked for twice, the window is there already.
    if (app.isAsking) return;
    app.isAsking = true;
    app.hold();
    const found = await find();
    if (!found) return show(gone());
    const now = found.here === found.version ? says('Ele entrou só em parte.', 'It went in only in part.')
        : says(`Ele fica no lugar do ${found.here}.`, `It takes the place of ${found.here}.`);
    show([says(`Voltar ao Versailles ${found.version}?`, `Go back to Versailles ${found.version}?`),
        `${now} ${says('As suas configurações continuam como estão. O sistema pede a sua senha.', 'Your settings stay as they are. The system asks for your password.')}`],
    says(`Voltar à ${found.version}`, `Go back to ${found.version}`), async () => show(await goBack(programs)));
});
app.run([]);
