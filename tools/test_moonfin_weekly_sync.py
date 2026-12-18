#!/usr/bin/env python3
"""Isolated Git tests for Moonfin weekly published-tag reconciliation."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('moonfin_weekly_sync.sh').resolve()


class WeeklySyncTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.seed = self.root / 'seed'
        self.upstream = self.root / 'upstream.git'
        self.origin = self.root / 'origin.git'
        self.repo = self.root / 'repo'
        self.seed.mkdir()
        self.git(self.seed, 'init', '-b', 'main')
        self.git(self.seed, 'config', 'user.name', 'Test')
        self.git(self.seed, 'config', 'user.email', 'test@example.com')
        (self.seed / 'base.txt').write_text('base\n')
        self.git(self.seed, 'add', 'base.txt')
        self.git(self.seed, 'commit', '-m', 'base')
        self.git(self.seed, 'tag', 'v1')
        self.git(self.root, 'clone', '--bare', str(self.seed), str(self.upstream))
        self.git(self.root, 'clone', '--bare', str(self.upstream), str(self.origin))
        self.git(self.root, 'clone', str(self.origin), str(self.repo))
        self.git(self.repo, 'config', 'user.name', 'Test')
        self.git(self.repo, 'config', 'user.email', 'test@example.com')
        self.git(self.repo, 'remote', 'add', 'upstream', str(self.upstream))
        self.git(self.repo, 'switch', '-c', 'aaos-deploy')

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, cwd, *args):
        return subprocess.run(['git', *args], cwd=cwd, check=True, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout.strip()

    def script(self, command):
        env = dict(os.environ, MOONFIN_REPO=str(self.repo), MOONFIN_BRANCH='aaos-deploy', MOONFIN_TAG='v2')
        return subprocess.run(['bash', str(SCRIPT), command], cwd=self.repo, env=env,
                              text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def upstream_v2(self, text='upstream\n'):
        (self.seed / 'base.txt').write_text(text)
        self.git(self.seed, 'add', 'base.txt')
        self.git(self.seed, 'commit', '-m', 'v2')
        self.git(self.seed, 'tag', 'v2')
        self.git(self.seed, 'push', str(self.upstream), 'main', '--tags')

    def test_clean_published_tag_merge_and_current(self):
        (self.repo / 'fork.txt').write_text('fork\n')
        self.git(self.repo, 'add', 'fork.txt')
        self.git(self.repo, 'commit', '-m', 'fork')
        self.git(self.repo, 'push', '-u', 'origin', 'aaos-deploy')
        self.upstream_v2()
        result = self.script('sync')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn('merged-clean', result.stdout)
        self.assertTrue((self.repo / 'fork.txt').exists())
        self.assertEqual(self.script('sync').returncode, 0)  # unpublished merge is ready for release
        self.git(self.repo, 'push', 'origin', 'aaos-deploy')
        self.assertEqual(self.script('sync').returncode, 10)

    def test_conflict_is_preserved_and_commit_requires_resolution(self):
        (self.repo / 'base.txt').write_text('fork\n')
        self.git(self.repo, 'add', 'base.txt')
        self.git(self.repo, 'commit', '-m', 'fork')
        self.git(self.repo, 'push', '-u', 'origin', 'aaos-deploy')
        self.upstream_v2()
        result = self.script('sync')
        self.assertEqual(result.returncode, 20, result.stdout)
        self.assertIn('base.txt', result.stdout)
        self.assertEqual(self.script('commit').returncode, 21)
        (self.repo / 'base.txt').write_text('resolved\n')
        self.git(self.repo, 'add', 'base.txt')
        result = self.script('commit')
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual((self.repo / 'base.txt').read_text(), 'resolved\n')
        self.assertEqual(self.git(self.repo, 'rev-parse', '-q', '--verify', 'MERGE_HEAD') if (self.repo / '.git/MERGE_HEAD').exists() else '', '')


if __name__ == '__main__':
    unittest.main()
