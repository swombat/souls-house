"""Mira's Rails wrapper hands app code one Rails key and none of her credentials."""
import json
import os
from pathlib import Path
import runpy
import sys
import unittest
from unittest.mock import patch

RUNTIME = Path(__file__).resolve().parents[2] / 'agent-runtime'
KEYS = {'development': 'fake-dev', 'test': 'fake-test'}


class DevelopmentTest(unittest.TestCase):
    def run_wrapper(self, *argv, **env):
        with patch.dict(os.environ, env, clear=True), patch.object(sys, 'argv', ['mira-rails', *argv]), \
                patch.object(Path, 'read_text', return_value=json.dumps(KEYS)) as read, \
                patch.object(os, 'execve') as execute:
            try:
                runpy.run_path(str(RUNTIME / 'mira-rails'), run_name='__main__')
            except SystemExit:
                return None, read
        program, args, environment = execute.call_args.args
        self.assertEqual((program, args), ('bin/rails', ['bin/rails', *argv]))
        return environment, read

    def test_rails_gets_the_key_for_its_environment_and_nothing_secret(self):
        kept = {'PATH': '/usr/bin', 'PGHOST': '/private/socket'}
        secret = {'SOULSHOUSE_BEARER_TOKEN': 'fake', 'OPENAI_API_KEY': 'fake', 'GH_CONFIG_DIR': '/fake',
                  'SOPS_AGE_KEY_FILE': '/fake', 'RAILS_MASTER_KEY': 'inherited'}
        environment, _ = self.run_wrapper('test', 'test/example_test.rb', **kept, **secret)
        self.assertEqual(environment, {**kept, 'RAILS_ENV': 'test', 'RAILS_MASTER_KEY': 'fake-test'})
        environment, _ = self.run_wrapper('runner', '1', **kept, **secret)
        self.assertEqual(environment, {**kept, 'RAILS_ENV': 'development', 'RAILS_MASTER_KEY': 'fake-dev'})

    def test_production_is_refused_before_any_key_is_read(self):
        environment, read = self.run_wrapper('runner', '1', RAILS_ENV='production')
        self.assertIsNone(environment)
        read.assert_not_called()

    def test_the_private_database_is_started_without_a_tcp_listener(self):
        # Read, not run: the script's Postgres paths are fixed to the resident image.
        self.assertIn("listen_addresses=''", (RUNTIME / 'mira-dev-db').read_text())


if __name__ == '__main__':
    unittest.main()
