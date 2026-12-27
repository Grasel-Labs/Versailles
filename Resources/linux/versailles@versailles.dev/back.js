// The way back to the version before, for a new one that starts and falls before it is open. The program cannot offer it: it is not
// there. The extension does, and the menu of the icon too (`way-back.js`), for when neither of them opens. `versailles-install`, which
// the system runs after the person typed the password, does the exchange.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

// Where the installer keeps the version before, which only the administrator can write to.
const KEPT = '/var/lib/versailles/', ASKS = '/usr/bin/pkexec', QUERY = '/usr/bin/dpkg-query';
const OPENINGS = 3;

export const read = path => {
    try { return new TextDecoder().decode(GLib.file_get_contents(path)[1]).trim(); } catch { return null; }
};
export const says = (pt, en) => GLib.get_language_names()[0].startsWith('pt') ? pt : en;

const numbers = version => /^\d+\.\d+\.\d+$/.test(version ?? '') ? version.split('.').map(Number) : null;
/** Below zero when `a` is the older one. */
const compare = (a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2];
export const copyOf = (version, kept = KEPT) => `${kept}previous-${version}.deb`;

/**
 * @param {?string} here the version that is installed
 * @param {boolean} isHalf it did not go in whole: a copy of it serves too
 * @returns {?string} the newest version there is a copy of, to go back to
 */
export function previous(here, isHalf = false, kept = KEPT) {
    const limit = numbers(here), found = [];
    if (!limit) return null;
    try {
        const files = Gio.File.new_for_path(kept).enumerate_children('standard::name,standard::size', Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, null);
        for (let file; (file = files.next_file(null));) {
            const version = numbers(file.get_name().match(/^previous-(.*)\.deb$/)?.[1]);
            if (version && file.get_size() > 0 && compare(version, limit) < (isHalf ? 1 : 0)) found.push(version);
        }
    } catch {
        return null;
    }
    return found.sort(compare).pop()?.join('.') ?? null;
}

/**
 * How the package is on this computer, as the system says it. An exchange that stopped in the middle leaves it neither in nor out.
 * @returns {Promise<{here: ?string, isHalf: boolean}>}
 */
export async function installed(query = QUERY) {
    try {
        const process = Gio.Subprocess.new([query, '-W', '-f', '${db:Status-Status} ${Version}', 'versailles'],
            Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE);
        const said = await new Promise((done, fail) => process.communicate_utf8_async(null, null, (_process, result) => {
            try { done(process.communicate_utf8_finish(result)[1]); } catch (error) { fail(error); }
        }));
        const [status, here] = said.trim().split(' ');
        return {here: here ?? null, isHalf: /^(half-|unpacked)/.test(status)};
    } catch {
        return {here: null, isHalf: false};
    }
}

/** Asks the system, which asks for the password. Gives what to tell the person. */
export async function goBack(programs, asks = ASKS) {
    const launcher = new Gio.SubprocessLauncher({flags: Gio.SubprocessFlags.STDOUT_SILENCE | Gio.SubprocessFlags.STDERR_SILENCE});
    // It refuses to run with a shell it does not know.
    launcher.unsetenv('SHELL');
    let code = -1;
    try {
        const process = launcher.spawnv([asks, '--disable-internal-agent', `${programs}versailles-install`, 'back']);
        await new Promise(done => process.wait_async(null, done));
        if (process.get_if_exited()) code = process.get_exit_status();
    } catch { /* It did not start: said as any other failure. */ }
    // The numbers of `versailles-install`, and the two of `pkexec`: closed by the person, and not allowed.
    const failed = says('Não deu para voltar à versão anterior', "Couldn't go back to the previous version");
    switch (code) {
    case 0:
        return [says('A versão anterior do Versailles está de volta', 'The previous version of Versailles is back'),
            says('Saia da sua conta e entre de novo para usar.', 'Log out and in again to use it.')];
    case 126:
        return [says('Nada mudou no Versailles', 'Nothing changed in Versailles'),
            says('Você fechou a janela da senha. Dá para voltar quando quiser, pelo menu do ícone.',
                'You closed the password window. You can still go back at any time, from the menu of the icon.')];
    case 127:
        return [failed, says('O sistema não autorizou. Nada mudou.', "The system didn't allow it. Nothing changed.")];
    case 13:
        return [failed, says('Outro programa está instalando agora. Tente daqui a pouco.', 'Another program is installing right now. Try again shortly.')];
    case 16:
        return [failed, says('A troca parou no meio, e a cópia continua guardada. Tente de novo pelo menu do ícone.',
            'It stopped halfway, and the copy is still here. Try again from the menu of the icon.')];
    case 17:
        return [failed, says('Falta espaço no disco. Libere espaço e tente de novo.', 'The disk is full. Free up some space and try again.')];
    default:
        return [failed, says('Baixe-a pela página do Versailles no GitHub.', "Download it from the page of Versailles on GitHub.")];
    }
}

export class WayBack {
    /**
     * @param {string} programs the folder of the package
     * @param {?string} loaded the version this extension came in
     * @param {object} tray where the shell shows its notices (`messageTray.js`)
     */
    constructor(programs, loaded, tray, {kept = KEPT, asks = ASKS, query = QUERY} = {}) {
        Object.assign(this, {_programs: programs, _loaded: loaded, _tray: tray, _kept: kept, _asks: asks, _query: query, _openings: 0});
    }

    began() {
        this._openings++;
        this._offerToEnd();
    }

    opened() { this._openings = 0; }

    /** The program ended. Said again only after as many more that did not open. */
    left() {
        if (this._openings < OPENINGS) return;
        this._openings = 0;
        const version = this._previous();
        if (!version) return;
        this._offer(version, says(`O Versailles ${this._loaded} não abre`, `Versailles ${this._loaded} does not open`), () => this._previous());
    }

    /** The power went, or the installer was ended, in the middle of an exchange: the next opening is the time to finish it. */
    async _offerToEnd() {
        const find = async () => {
            const {here, isHalf} = await installed(this._query);
            return isHalf ? previous(here, true, this._kept) : null;
        };
        const version = await find();
        if (version) this._offer(version, says('A troca de versão do Versailles parou no meio', 'Changing the version of Versailles stopped halfway'), find);
    }

    _offer(version, title, find) {
        const notice = this._notice(title, says(`A versão ${version} ainda está neste computador.`, `Version ${version} is still on this computer.`));
        notice.addAction(says(`Voltar à ${version}`, `Go back to ${version}`), () => this._goBack(version, find));
        this._show(notice);
    }

    /** Of another package until the next login, the two may only not understand each other. */
    _previous() { return read(`${this._programs}version.txt`) === this._loaded ? previous(this._loaded, false, this._kept) : null; }

    _notice(title, body) {
        return new this._tray.Notification({source: this._tray.getSystemSource(), title, body, urgency: this._tray.Urgency.CRITICAL});
    }

    _show(notice) { this._tray.getSystemSource().addNotification(notice); }

    async _goBack(version, find) {
        // The notice may have waited for hours: no password is asked for a copy that went away.
        if (await find() !== version) {
            this._show(this._notice(...gone()));
            return;
        }
        this._show(this._notice(...await goBack(this._programs, this._asks)));
    }
}

export const gone = () => [says('Não há uma versão anterior para voltar', 'There is no previous version to go back to'),
    says('As versões estão na página do Versailles no GitHub.', 'The versions are on the page of Versailles on GitHub.')];
