from contextlib import closing
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import tempfile

POLICY_BYTES = 1580
TARGET = ('AppleIssued', 'apple.com', '^gs-loc$|^gs-loc-cn$')


def create_sample(path):
    with closing(sqlite3.connect(path)) as db, db:
        db.execute('CREATE TABLE admin(key TEXT PRIMARY KEY, ival INTEGER, bval BLOB)')
        db.execute(
            'CREATE TABLE rules(policyName TEXT, domainSuffix TEXT, labelRegex TEXT, '
            'policies BLOB, transparentConnection INTEGER)'
        )
        db.execute("INSERT INTO admin VALUES('version', 131, NULL)")
        db.execute(
            'INSERT INTO rules VALUES(?,?,?,?,0)',
            (*TARGET, bytes([0xA5]) * POLICY_BYTES),
        )
        db.execute(
            'INSERT INTO rules VALUES(?,?,?,?,0)',
            ('OtherPolicy', 'example.com', '^www$', b'keep-me'),
        )
        db.execute('PRAGMA user_version=3')


def contents(path):
    with closing(sqlite3.connect(path)) as db:
        admin = db.execute('SELECT key, ival, bval FROM admin ORDER BY key').fetchall()
        version = db.execute('PRAGMA user_version').fetchone()[0]
        rules = db.execute(
            'SELECT policyName, domainSuffix, labelRegex, policies, transparentConnection '
            'FROM rules ORDER BY policyName, domainSuffix, labelRegex'
        ).fetchall()
        return admin, version, rules


def main():
    root = Path(__file__).resolve().parents[1]
    src = root / 'src'
    cc = os.environ.get('CC') or shutil.which('gcc') or shutil.which('cc')
    if not cc:
        raise SystemExit('No C compiler found (gcc/cc)')

    with tempfile.TemporaryDirectory(prefix='wloc-rules-test-') as tmp:
        temp = Path(tmp).resolve()
        sample = temp / 'sample.sqlite3'
        live = temp / 'live.sqlite3'
        backup = temp / 'backup.sqlite3'
        binary = temp / 'test_rules'
        harness = temp / 'harness.c'

        create_sample(sample)
        harness.write_text(
            '#include "helper.h"\n#include "rules.h"\n'
            'int main(int argc, char **argv) {\n'
            '    const char *cmd = wloc_helper_command(argc, argv);\n'
            '    return cmd ? run_rules_command(cmd) : 64;\n}\n',
            encoding='utf-8',
        )
        subprocess.run(
            [
                cc, '-std=gnu11', '-Wall', '-Wextra', '-Werror', f'-I{src}',
                f'-DWLOC_LIVE_DB="{live}"', f'-DWLOC_BACKUP_DB="{backup}"',
                str(harness), str(src / 'rules.c'), str(src / 'localization.c'),
                str(src / 'helper.c'), '-lsqlite3', '-o', str(binary),
            ],
            check=True,
        )

        baseline = contents(sample)
        expected = baseline[:2] + ([r for r in baseline[2] if r[:3] != TARGET],)

        def run(cmd, want=0, language=None):
            args = [str(binary), cmd]
            if language is not None:
                args.append(language)
            res = subprocess.run(args, text=True, capture_output=True, timeout=12)
            assert res.returncode == want, (cmd, res.returncode, res.stdout, res.stderr)
            return res.stdout + res.stderr

        def reset():
            if backup.exists() or backup.is_symlink():
                backup.unlink()
            shutil.copyfile(sample, live)
            os.chmod(live, 0o600)

        reset()
        assert 'Target rule: present' in run('check') and not backup.exists()
        run('apply')
        assert contents(live) == expected and contents(backup) == baseline
        assert (backup.stat().st_mode & 0o777) == 0o600
        assert 'absent' in run('check')
        assert 'already absent' in run('apply')
        run('restore')
        assert contents(live) == baseline
        assert 'already present' in run('restore')
        print('PASS check, backup, apply, idempotent repeat, and restore')

        reset()
        assert '目标规则：存在' in run('check:zh-Hans')
        assert 'Target rule: present' in run('check:en')
        for bad in ('check:', 'check:fr', 'check:zh-Hans:en', 'invalid:zh-Hans'):
            run(bad, 64)
        assert '修改完成' in run('apply:zh-Hans')
        assert contents(live) == expected and contents(backup) == baseline
        assert '恢复完成' in run('restore:zh-Hans')
        assert contents(live) == baseline
        print('PASS bilingual helper protocol and invalid argument rejection')

        reset()
        with closing(sqlite3.connect(live)) as db, db:
            db.execute("UPDATE admin SET ival=132 WHERE key='version'")
        changed = contents(live)
        assert 'Expected content 131' in run('apply', 1)
        assert contents(live) == changed and not backup.exists()
        print('PASS unexpected content version refused')

        reset()
        with closing(sqlite3.connect(live)) as db, db:
            db.execute('BEGIN IMMEDIATE')
            assert 'busy' in run('apply', 1).lower() or 'locked' in run('apply', 1).lower()
        assert contents(live) == baseline and not backup.exists()
        print('PASS locked database refused')

        reset()
        backup.symlink_to(sample)
        assert 'private backup' in run('apply', 1)
        assert contents(live) == baseline
        print('PASS symlink backup refused')

        reset()
        keeper = sqlite3.connect(live)
        keeper.execute('PRAGMA journal_mode=WAL')
        keeper.execute('PRAGMA wal_autocheckpoint=0')
        keeper.execute("INSERT INTO admin VALUES('testWal', 42, NULL)")
        keeper.commit()
        wal_baseline = contents(live)
        wal_expected = wal_baseline[:2] + (expected[2],)
        run('apply')
        assert contents(live) == wal_expected and contents(backup) == wal_baseline
        run('restore')
        assert contents(live) == wal_baseline
        keeper.close()
        print('PASS WAL snapshot, transaction, and restore')


if __name__ == '__main__':
    main()
