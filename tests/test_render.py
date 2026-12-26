"""config/nginx.conf renders to the edge it is meant to be, with the defaults and with every option on.

The renders use this repo's own quadlet-lib (ql_render) and render_args (scripts/render-args.sh), the
calls scripts/install.sh makes, and are parsed with a small nginx tokenizer: doors (listen), allowed
peers (geo), per-product hostnames (server_name), routes (locations), the product -> port map and the
masked access log. tests/nginx-t.sh runs the pinned image's real `nginx -t` on the same renders.
"""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
EXAMPLE = REPO / 'config/woow-mcp-edge.env.example'
FIXTURE = REPO / 'tests/fixtures/second-door.env'
UNIT = REPO / 'quadlet/woow-mcp-edge.container'
PRODUCTS = {'headscale': '18500', 'emqx': '18501', 'hermes': '18502', 'n8n': '18503', 'odoo': '18504',
            'litellm': '18505', 'nextcloud': '18506', 'opendesign': '18507', 'k8s': '18508'}
RENDER = r'''
set -euo pipefail
. scripts/lib/quadlet-lib.sh
. scripts/render-args.sh
export QL_ENV_MODE_CHECK=0
ql_env_load "$1"
RENDER_ARGS=()
render_args "$1"
ql_render config/nginx.conf "$1" quadlet/render-vars - "${RENDER_ARGS[@]}"
'''
PROXY = 'http://127.0.0.1:$mcp_port/$mcp_path$is_args$args'


def render(envfile):
    return subprocess.run(['bash', '-c', RENDER, 'render', str(envfile)], cwd=REPO, capture_output=True, text=True)


def render_settings(text):
    with tempfile.NamedTemporaryFile('w', suffix='.env', delete=False) as f:
        f.write(text)
    try:
        return render(f.name)
    finally:
        Path(f.name).unlink()


def tokenize(s):
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c.isspace():
            i += 1
        elif c == '#':
            j = s.find('\n', i)
            i = n if j < 0 else j
        elif c in '{};':
            out.append(c)
            i += 1
        elif c in '"\'':
            j, buf = i + 1, []
            while s[j] != c:
                if s[j] == '\\' and s[j + 1] == c:
                    j += 1
                buf.append(s[j])
                j += 1
            out.append(''.join(buf))
            i = j + 1
        else:
            j = i
            while j < n and not s[j].isspace() and s[j] not in '{};':
                j += 1
            out.append(s[i:j])
            i = j
    return out


def parse(text):
    """[(name, [args], children or None)], nginx's directive tree."""
    it = iter(tokenize(text))

    def block():
        items, cur = [], []
        for t in it:
            if t == ';':
                items.append((cur[0], cur[1:], None))
                cur = []
            elif t == '{':
                items.append((cur[0], cur[1:], block()))
                cur = []
            elif t == '}':
                return items
            else:
                cur.append(t)
        return items
    return block()


def find(items, name, *args):
    return [x for x in items if x[0] == name and list(x[1][:len(args)]) == list(args)]


def http(conf):
    return find(parse(conf), 'http')[0][2]


def servers(conf):
    return [s[2] for s in find(http(conf), 'server')]


def listens(server):
    return [' '.join(a) for n, a, _ in server if n == 'listen']


def table(block):
    return {n: (a[0] if a else '') for n, a, _ in block}


def pcre(rx):
    """An nginx regex as Python's re: (?<name>...) is (?P<name>...)."""
    return re.compile(rx.replace('(?<', '(?P<'))


def regex_location(server):
    (loc,) = [x for x in find(server, 'location', '~')]
    return pcre(loc[1][1]), loc[2]


class Defaults(unittest.TestCase):
    def setUp(self):
        p = render(EXAMPLE)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stderr.strip(), '', 'the defaults render without warnings')
        self.conf = p.stdout

    def test_one_shared_door_and_the_health_port(self):
        self.assertEqual([listens(s) for s in servers(self.conf)],
                         [['127.0.0.1:18590 default_server'], ['127.0.0.1:18591']])

    def test_no_per_product_hostnames(self):
        names = [a for s in servers(self.conf) for n, a, _ in s if n == 'server_name']
        self.assertEqual(names, [['_']])

    def test_only_this_host_may_connect(self):
        (geo,) = find(http(self.conf), 'geo', '$edge_peer_ok')
        self.assertEqual(table(geo[2]), {'default': '0', '127.0.0.1/32': '1'})

    def test_renders_cleanly(self):
        self.assertNotIn('@@', self.conf)
        self.assertNotIn('\n\n\n', self.conf)
        self.assertNotRegex(self.conf, r'[ \t]\n', 'no trailing blanks')

    def test_product_port_map(self):
        (m,) = find(http(self.conf), 'map', '$mcp_product', '$mcp_port')
        self.assertEqual(table(m[2]), dict(default='', **PRODUCTS))

    def test_shared_door_routes(self):
        shared = servers(self.conf)[0]
        rx, body = regex_location(shared)
        m = rx.fullmatch('/emqx/private_Ab_9-x/mcp')
        self.assertEqual((m['mcp_product'], m['mcp_path']), ('emqx', 'private_Ab_9-x/mcp'))
        self.assertTrue(rx.fullmatch('/litellm/private_t/mcp/'))
        for uri in ('/emqx/', '/emqx/api/v5/status', '/emqx/private_t/sse', '/emqx/private_t/mcp/x',
                    '/EMQX/private_t/mcp', '/private_t/mcp', '/emqx/private_/mcp', '/emqx/private_t%2F/mcp'):
            self.assertIsNone(rx.fullmatch(uri), uri)
        self.assertIn(('if', ['($mcp_port', '=', '', ')'], [('return', ['404'], None)]), body)
        self.assertIn(('proxy_pass', [PROXY], None), body)
        self.assertIn(('location', ['/'], [('return', ['404'], None)]), shared)
        self.assertIn(('if', ['($edge_peer_ok', '=', '0)'], [('return', ['403'], None)]), shared)
        self.assertEqual(find(shared, 'limit_req'), [('limit_req', ['zone=edge_req', 'burst=200', 'nodelay'], None)])
        self.assertEqual(find(shared, 'limit_conn'), [('limit_conn', ['edge_conn', '64'], None)])

    def test_health_server(self):
        health = servers(self.conf)[-1]
        self.assertIn(('location', ['=', '/healthz'], [('return', ['200', 'ok\\n'], None)]), health)
        self.assertIn(('location', ['/'], [('return', ['404'], None)]), health)
        self.assertIn(('access_log', ['off'], None), health)

    def test_tokens_never_reach_the_log(self):
        h = http(self.conf)
        (m,) = find(h, 'map', '$uri', '$edge_log_path')
        rules = [(pcre(n[1:]), a[0]) for n, a, _ in m[2] if n.startswith('~')]

        def logged(uri):
            for rx, repl in rules:
                hit = rx.fullmatch(uri)
                if hit:
                    return repl.replace('$log_product', hit.groupdict().get('log_product') or '')
            return table(m[2])['default']
        self.assertEqual(logged('/emqx/private_SECRET/mcp'), '/emqx/private_***/mcp')
        self.assertEqual(logged('/private_SECRET/mcp/'), '/private_***/mcp')
        self.assertEqual(logged('/emqx/private_SECRET/whatever'), '(other)')
        (fmt,) = find(h, 'log_format', 'edge')
        self.assertIn('$edge_log_path', ' '.join(fmt[1]))
        self.assertNotRegex(' '.join(fmt[1]), r'\$(request_uri|uri|request|args)\b')
        self.assertEqual(find(h, 'access_log'), [('access_log', ['/dev/stdout', 'edge'], None)])
        self.assertEqual(find(parse(self.conf), 'error_log'), [('error_log', ['/dev/stderr', 'crit'], None)])


class EveryOptionOn(unittest.TestCase):
    def setUp(self):
        p = render(FIXTURE)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.conf = p.stdout
        self.shared, self.product, self.health = servers(self.conf)

    def test_second_door_on_both_mcp_servers(self):
        self.assertEqual(listens(self.shared), ['127.0.0.1:18590 default_server', '18592 default_server'])
        self.assertEqual(listens(self.product), ['127.0.0.1:18590', '18592'])
        self.assertEqual(listens(self.health), ['127.0.0.1:18591'])

    def test_peers(self):
        (geo,) = find(http(self.conf), 'geo', '$edge_peer_ok')
        self.assertEqual(table(geo[2]), {'default': '0', '127.0.0.1/32': '1', '192.0.2.10/32': '1',
                                         '198.51.100.0/24': '1', '2001:db8::7/128': '1'})

    def test_per_product_hostnames(self):
        (name,) = [a for n, a, _ in self.product if n == 'server_name']
        self.assertEqual(name, ['~^(?<mcp_product>[a-z0-9]+)-mcp\\.example\\.com$'])
        rx = pcre(name[0][1:])
        self.assertEqual(rx.fullmatch('emqx-mcp.example.com')['mcp_product'], 'emqx')
        for host in ('emqx-mcp.exampleXcom', 'a.emqx-mcp.example.com', 'emqx-mcp.example.com.evil.net', '-mcp.example.com'):
            self.assertIsNone(rx.fullmatch(host), host)

    def test_per_product_routes(self):
        rx, body = regex_location(self.product)
        self.assertEqual(rx.fullmatch('/private_t0k-en/mcp')['mcp_path'], 'private_t0k-en/mcp')
        for uri in ('/emqx/private_t/mcp', '/', '/api', '/private_t/sse'):
            self.assertIsNone(rx.fullmatch(uri), uri)
        self.assertIn(('if', ['($mcp_port', '=', '', ')'], [('return', ['404'], None)]), body)
        self.assertIn(('proxy_pass', [PROXY], None), body)
        self.assertIn(('if', ['($edge_peer_ok', '=', '0)'], [('return', ['403'], None)]), self.product)
        self.assertIn(('location', ['/'], [('return', ['404'], None)]), self.product)

    def test_renders_cleanly(self):
        self.assertNotIn('@@', self.conf)
        self.assertNotIn('\n\n\n', self.conf)


class Settings(unittest.TestCase):
    def test_bad_values_are_refused(self):
        bad = [('EDGE_PRODUCT_HOST_SUFFIX', 'mcp.example.com'), ('EDGE_PRODUCT_HOST_SUFFIX', '-MCP.example.com'),
               ('EDGE_PRODUCT_HOST_SUFFIX', '-mcp..example.com'), ('EDGE_PRODUCT_HOST_SUFFIX', '-mcp'),
               ('EDGE_PRODUCT_HOST_SUFFIX', '-mcp.example.com;'), ('EDGE_REMOTE_PORT', '18590'),
               ('EDGE_REMOTE_PORT', '18591'), ('EDGE_REMOTE_PORT', '18505'), ('EDGE_REMOTE_PORT', '80'),
               ('EDGE_REMOTE_PORT', '70000'), ('EDGE_REMOTE_PORT', 'abc'), ('EDGE_REMOTE_PEERS', '0.0.0.0/0'),
               ('EDGE_REMOTE_PEERS', '300.1.1.1'), ('EDGE_REMOTE_PEERS', '10.0.0.1/33'),
               ('EDGE_REMOTE_PEERS', 'example.com'), ('EDGE_REMOTE_PEERS', '10.0.0.1;')]
        for key, value in bad:
            extra = 'EDGE_REMOTE_PORT=18592\n' if key == 'EDGE_REMOTE_PEERS' else ''
            p = render_settings(f'{extra}{key}={value}\n')
            self.assertNotEqual(p.returncode, 0, (key, value, p.stdout))
            self.assertIn(key, p.stderr, (key, value))

    def test_half_configured_second_door_warns(self):
        p = render_settings('EDGE_REMOTE_PEERS=192.0.2.10\n')
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn('EDGE_REMOTE_PORT is empty', p.stderr)
        p = render_settings('EDGE_REMOTE_PORT=18592\n')
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn('EDGE_REMOTE_PEERS is empty', p.stderr)

    def test_every_token_is_whitelisted(self):
        allowed = {line.strip() for line in (REPO / 'quadlet/render-vars').read_text().splitlines()
                   if line.strip() and not line.startswith('#')}
        used = set()
        for f in (REPO / 'config').iterdir():
            used |= set(re.findall(r'@@([A-Za-z_][A-Za-z0-9_]*)@@', f.read_text()))
        self.assertEqual(used - allowed, set())


class UnitAndConfigAgree(unittest.TestCase):
    def test_unit(self):
        unit = UNIT.read_text()
        for line in ('Pull=never', 'Network=host', 'ReadOnly=true', 'DropCapability=ALL', 'NoNewPrivileges=true',
                     'Volume=%h/.config/woow-mcp-edge/nginx.conf:/etc/nginx/nginx.conf:ro,Z',
                     'HealthCmd=wget -q -O /dev/null http://127.0.0.1:18591/healthz || exit 1',
                     'SuccessExitStatus=143', 'WantedBy=default.target'):
            self.assertIn('\n' + line + '\n', unit)


if __name__ == '__main__':
    unittest.main()
