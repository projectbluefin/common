# See https://github.com/bazaar-org/bazaar/blob/main/docs/overview.md#hooks

import os, subprocess, sys

unix_timestamp      = os.getenv('BAZAAR_HOOK_INITIATED_UNIX_STAMP')
unix_timestamp_usec = os.getenv('BAZAAR_HOOK_INITIATED_UNIX_STAMP_USEC')

hook_id            = os.getenv('BAZAAR_HOOK_ID')
hook_type          = os.getenv('BAZAAR_HOOK_TYPE')
was_aborted        = os.getenv('BAZAAR_HOOK_WAS_ABORTED')
dialog_id          = os.getenv('BAZAAR_HOOK_DIALOG_ID')
dialog_response_id = os.getenv('BAZAAR_HOOK_DIALOG_RESPONSE_ID')

non_transaction_appid = os.getenv('BAZAAR_APPID')
transaction_appid     = os.getenv('BAZAAR_TS_APPID')
transaction_type      = os.getenv('BAZAAR_TS_TYPE')

stage     = os.getenv('BAZAAR_HOOK_STAGE')
stage_idx = os.getenv('BAZAAR_HOOK_STAGE_IDX')

# ---

def spawn_and_detach(args):
    subprocess.Popen(args, start_new_session=True, stdout=subprocess.DEVNULL)

def make_popup_terminal_argv(cmd):
    brew_env = 'eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv 2>/dev/null)"'
    pause = 'echo; echo "------------------"; echo "Process completed. Press ENTER to close..."; read -r'
    full_cmd = f'{brew_env}; {cmd}; {pause}'
    return [
        'flatpak-spawn', '--host',
        'xdg-terminal-exec',
        '--app-id=io.github.kolunmi.Bazaar',
        '--title=Bazaar',
        '--',
        'bash', '-c', full_cmd
    ]

def spawn_chairlift_dx_mode():
    chairlift = '/home/linuxbrew/.linuxbrew/bin/chairlift-wrapper'
    spawn_and_detach(['flatpak-spawn', '--host', chairlift, '--dx-mode'])

def spawn_brew(app, tap='ublue-os/tap'):
    brew = '/home/linuxbrew/.linuxbrew/bin/brew'
    cmd = f'{brew} tap {tap}; {brew} trust {tap}; {brew} install --cask {app}'
    spawn_and_detach(make_popup_terminal_argv(cmd))

def spawn_chairlift(*args):
    spawn_and_detach([
        'flatpak-spawn', '--host',
        '/home/linuxbrew/.linuxbrew/bin/chairlift-wrapper',
        *args,
    ])

def spawn_flatpark_install(appid):
    cmd = f'flatpak install --system flatpark {appid}'
    spawn_and_detach(make_popup_terminal_argv(cmd))

def handle_steam():
    match stage:
        case 'setup':
            if transaction_type == 'install' and transaction_appid == 'com.valvesoftware.Steam':
                return 'ok'
            else:
                return 'pass'

        case 'setup-dialog':
            return 'ok'

        case 'teardown-dialog':
            if dialog_response_id == 'open-chairlift':
                return 'ok'
            else:
                return 'abort'

        case 'catch':
            return 'abort'

        case 'action':
            try:
                spawn_chairlift()
            except:
                pass
            return ''

        case 'teardown':
            return 'deny'

ANDROID_STUDIO_APPID = 'com.google.AndroidStudio'

def handle_jetbrains():
    def appid_is_jetbrains(appid):
        return appid.startswith('com.jetbrains.') or appid == ANDROID_STUDIO_APPID

    # Bazaar dialogs are static text, so the hook defines one dialog per app
    # family and shows only the one naming the app being installed.
    def dialog_for(appid):
        return 'android-studio-warning' if appid == ANDROID_STUDIO_APPID else 'jetbrains-warning'

    match stage:
        case 'setup':
            if transaction_type == 'install' and appid_is_jetbrains(transaction_appid):
                return 'ok'
            else:
                return 'pass'

        case 'setup-dialog':
            return 'ok' if dialog_id == dialog_for(transaction_appid) else 'pass'

        case 'teardown-dialog':
            return 'ok' if dialog_response_id == 'run-devmode' else 'abort'

        case 'catch':
            return 'abort'

        case 'action':
            try:
                if dialog_response_id == 'run-devmode':
                    spawn_chairlift_dx_mode()
            except:
                pass
            return ''

        case 'teardown':
            return 'deny'

IDE_HOOKS = {
    'vscode':   (lambda appid: appid == 'com.visualstudio.code', 'ublue-os/tap/visual-studio-code-linux'),
    'vscodium': (lambda appid: appid == 'com.vscodium.codium',   'ublue-os/tap/vscodium-linux'),
    'zed':      (lambda appid: appid.startswith('dev.zed.Zed'),  'zed'),
    'cursor':   (lambda appid: appid == 'co.anysphere.cursor',  'ublue-os/experimental-tap/cursor-linux', 'ublue-os/experimental-tap'),
    'antigravity': (lambda appid: appid == 'com.google.AntigravityIDE', 'ublue-os/tap/antigravity-ide-linux'),
}

def handle_ide(appid_matches, brew_pkg, tap='ublue-os/tap'):
    match stage:
        case 'setup':
            if transaction_type == 'install' and appid_matches(transaction_appid):
                return 'ok'
            else:
                return 'pass'

        case 'setup-dialog':
            return 'ok'

        case 'teardown-dialog':
            if dialog_response_id in ('download', 'run-devmode'):
                return 'ok'
            else:
                return 'abort'

        case 'catch':
            return 'abort'

        case 'action':
            try:
                if dialog_response_id == 'run-devmode':
                    spawn_chairlift_dx_mode()
                else:
                    spawn_brew(brew_pkg, tap)
            except:
                pass
            return ''

        case 'teardown':
            return 'deny'

# Apps whose Flathub build is end-of-life while FlatPark ships the maintained
# build under the same app ID. The blocklist matches by app ID only, so it would
# hide both sources; intercept the install and take it from FlatPark instead.
FLATPARK_HOOKS = {
    'megasync': 'nz.mega.MEGAsync',
}

def handle_flatpark(appid):
    match stage:
        case 'setup':
            if transaction_type == 'install' and transaction_appid == appid:
                return 'ok'
            else:
                return 'pass'

        case 'setup-dialog':
            return 'ok'

        case 'teardown-dialog':
            if dialog_response_id == 'install-flatpark':
                return 'ok'
            else:
                return 'abort'

        case 'catch':
            return 'abort'

        case 'action':
            try:
                spawn_flatpark_install(appid)
            except:
                pass
            return ''

        case 'teardown':
            return 'deny'

# ---

response = 'pass'
if hook_id == 'jetbrains-toolbox':
    response = handle_jetbrains()
elif hook_id == 'steam':
    response = handle_steam()
elif hook_id in IDE_HOOKS:
    response = handle_ide(*IDE_HOOKS[hook_id])
elif hook_id in FLATPARK_HOOKS:
    response = handle_flatpark(FLATPARK_HOOKS[hook_id])

print(response)
sys.exit(0)
