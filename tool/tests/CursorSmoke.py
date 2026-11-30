from pathlib import Path
import os
import subprocess
import tempfile

script = Path(__file__).parents[1] / 'install-cursor.ps1'
env = os.environ.copy()
env['PSModulePath'] = str(Path(env['SYSTEMROOT']) / 'System32/WindowsPowerShell/v1.0/Modules')
with tempfile.TemporaryDirectory(prefix='dotori-cursor-') as tmp:
    root = Path(tmp)
    vault = root / 'shared vault' / '\ubcf4\ud2b8'
    workspace = root / 'cursor workspace'
    mirror = root / 'mirror'
    vault.mkdir(parents=True)
    workspace.mkdir()
    (vault / 'shared-rules.md').write_text('shared', encoding='utf-8')
    (vault / 'user-rules.md').write_text('private', encoding='utf-8')
    def call(mode, expected=0, human=None):
        extra = ['-HumanVaultRoot', str(human)] if human else []
        p = subprocess.run(['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', str(script),
            '-Mode', mode, '-VaultRoot', str(vault), '-WorkspaceRoot', str(workspace), '-MirrorRoot', str(mirror)] + extra,
            capture_output=True, text=True, errors='replace', env=env)
        assert (p.returncode == 0) == (expected == 0), (p.stdout, p.stderr)
        return p
    source = vault / 'source/cursor-rules.mdc'
    target = workspace / '.cursor/rules/dotori.mdc'
    call('Report')
    assert not source.exists() and not target.exists() and not mirror.exists()
    call('Install')
    state, = mirror.glob('cursor-rule-*.json')
    assert source.is_file() and target.is_file() and state.is_file()
    prefix = 'The shared vault is '
    vault_line = next(line for line in target.read_text(encoding='utf-8').splitlines() if line.startswith(prefix))
    assert Path(vault_line[len(prefix):-1]).samefile(vault), vault_line
    assert '{{DOTORI_VAULT_ROOT}}' in source.read_text(encoding='utf-8')
    initial = target.read_bytes()
    target_time, state_time = target.stat().st_mtime_ns, state.stat().st_mtime_ns
    call('Install')
    assert target.read_bytes() == initial
    assert target.stat().st_mtime_ns == target_time and state.stat().st_mtime_ns == state_time
    source.write_text(source.read_text(encoding='utf-8') + '\nTest update.\n', encoding='utf-8')
    call('Install')
    assert b'Test update.' in target.read_bytes()
    human = root / 'human vault'
    human.mkdir()
    source.write_text(source.read_text(encoding='utf-8') + '\nHuman: {{DOTORI_HUMAN_VAULT_ROOT}}\n', encoding='utf-8')
    call('Install', expected=1)
    assert '{{DOTORI_HUMAN_VAULT_ROOT}}' not in target.read_text(encoding='utf-8')
    call('Install', human=human)
    human_line = next(line for line in target.read_text(encoding='utf-8').splitlines() if line.startswith('Human: '))
    assert Path(human_line.removeprefix('Human: ')).samefile(human), human_line
    target.write_text('user edited', encoding='utf-8')
    source.write_text(source.read_text(encoding='utf-8') + '\nLater update.\n', encoding='utf-8')
    call('Install', expected=1, human=human)
    assert target.read_text(encoding='utf-8') == 'user edited'
    assert b'Later update.' not in target.read_bytes()
    assert 'Later update.' in source.read_text(encoding='utf-8')
    absent = subprocess.run(['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', str(script),
        '-Mode', 'Install', '-VaultRoot', str(vault), '-WorkspaceRoot', str(root / 'missing'), '-MirrorRoot', str(mirror)],
        capture_output=True, text=True, errors='replace', env=env)
    assert absent.returncode != 0 and not (root / 'missing').exists()
    default = subprocess.run(['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', str(script),
        '-Mode', 'Install', '-VaultRoot', str(vault), '-HumanVaultRoot', str(human), '-MirrorRoot', str(mirror)],
        capture_output=True, text=True, errors='replace', env=env)
    assert default.returncode == 0, (default.stdout, default.stderr)
    assert (vault / '.cursor/rules/dotori.mdc').is_file()
    assert len(list(mirror.glob('cursor-rule-*.json'))) == 2
    print('PASS: report, Unicode paths, idempotence, source update, human vault, local edit conflict, default and explicit workspace')
