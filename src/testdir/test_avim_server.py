#!/usr/bin/env python3
#
# Used by test_avim_server.vim, only needs what comes with Python.
#
#   test_avim_server.py harness
#	a full-screen program with a prompt, in place of an AI harness
#   test_avim_server.py client {url} {step file}
#	what the web page does: see client()

import base64
import hashlib
import os
import re
import select
import signal
import socket
import struct
import sys
import time


# The agent {{{1

def harness():
    import tty
    tty.setraw(0)
    agent = sys.argv[sys.argv.index('--agent') + 1] if '--agent' in sys.argv else 'none'
    if agent == 'broken':
        sys.exit(1)
    lines = ['agent is ' + agent] + ['history %d' % i for i in range(30)]
    prompt = ''
    question = False

    def draw(*_):
        size = os.get_terminal_size(0)
        room = size.lines - 2
        shown = lines[-room:]
        out = '\x1b[?2026h\x1b[H'
        for i in range(room):
            out += (shown[i] if i < len(shown) else '') + '\x1b[K\r\n'
        out += '\x1b[1;38;2;97;175;239msize %dx%d\x1b[m\x1b[K\r\n' % (size.lines, size.columns)
        out += ('Sure? 1. Yes 2. No' if question else '> ' + prompt) + '\x1b[K\x1b[?2026l'
        os.write(1, out.encode())

    def stop(*_):
        os._exit(143)

    signal.signal(signal.SIGWINCH, draw)
    signal.signal(signal.SIGTERM, stop)
    os.write(1, b'\x1b[?1049h\x1b[?2004h\x1b[2J')
    draw()
    paste = False
    while True:
        try:
            keys = os.read(0, 65536).decode('utf-8', 'replace')
        except InterruptedError:
            continue
        if not keys:
            break
        for key in re.findall('\x1b\\[20[01]~|.', keys, re.S):
            if key == '\x1b[200~':
                paste = True
            elif key == '\x1b[201~':
                paste = False
            elif question:
                if key in '12\r':
                    lines.append('answer %r' % key)
                    question = False
            elif key == '\r' and not paste:
                if prompt == '/ask':
                    question = True
                elif prompt == '/edit':
                    with open('made.txt', 'w') as f:
                        f.write('one\n')
                    lines.append('edited')
                else:
                    lines.append('got <%s>' % prompt.replace('\n', '|'))
                prompt = ''
            else:
                prompt += key
        draw()


# ChaCha20-Poly1305, RFC 8439 {{{1

def rounds(x):
    def quarter(a, b, c, d):
        for i, j, k, n in ((a, b, d, 16), (c, d, b, 12), (a, b, d, 8), (c, d, b, 7)):
            x[i] = (x[i] + x[j]) & 0xffffffff
            v = x[k] ^ x[i]
            x[k] = (v << n | v >> (32 - n)) & 0xffffffff
    for _ in range(10):
        quarter(0, 4, 8, 12)
        quarter(1, 5, 9, 13)
        quarter(2, 6, 10, 14)
        quarter(3, 7, 11, 15)
        quarter(0, 5, 10, 15)
        quarter(1, 6, 11, 12)
        quarter(2, 7, 8, 13)
        quarter(3, 4, 9, 14)


def state(key, last):
    return list(struct.unpack('<16I', b'expand 32-byte k' + key + last))


def hchacha(key, last):
    x = state(key, last)
    rounds(x)
    return struct.pack('<8I', *(x[:4] + x[12:]))


def stream(key, counter, nonce, size):
    out = b''
    while len(out) < size:
        x = state(key, struct.pack('<I', counter) + nonce)
        y = list(x)
        rounds(y)
        out += struct.pack('<16I', *((a + b) & 0xffffffff for a, b in zip(x, y)))
        counter += 1
    return out[:size]


def tag(key, nonce, text):
    one = stream(key, 0, nonce, 32)
    r = int.from_bytes(one[:16], 'little') & 0x0ffffffc0ffffffc0ffffffc0fffffff
    acc = 0
    data = text + bytes(-len(text) % 16) + struct.pack('<QQ', 0, len(text))
    for i in range(0, len(data), 16):
        acc = (acc + int.from_bytes(data[i:i + 16] + b'\x01', 'little')) * r % (2 ** 130 - 5)
    return ((acc + int.from_bytes(one[16:], 'little')) % 2 ** 128).to_bytes(16, 'little')


class Cipher:
    def __init__(self, key):
        self.key = key
        self.count = 0

    def nonce(self):
        self.count += 1
        return bytes(4) + struct.pack('<Q', self.count - 1)

    def seal(self, text):
        nonce = self.nonce()
        text = bytes(a ^ b for a, b in zip(text, stream(self.key, 1, nonce, len(text))))
        return text + tag(self.key, nonce, text)

    def open(self, data):
        nonce = self.nonce()
        if tag(self.key, nonce, data[:-16]) != data[-16:]:
            raise ValueError('not from the server')
        return bytes(a ^ b for a, b in zip(data, stream(self.key, 1, nonce, len(data) - 16)))


# The page {{{1

class Page:
    def __init__(self, url, key=None, origin=None):
        m = re.match(r'http://([\d.]+:(\d+))/#([\w-]{22})$', url)
        host = m[1].split(':')[0]
        key = key or base64.urlsafe_b64decode(m[3] + '==')
        self.sock = socket.create_connection((host, int(m[2])), 5)
        ask = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall(('GET /ws HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\n'
            'Connection: Upgrade\r\nSec-WebSocket-Key: %s\r\nSec-WebSocket-Version: 13\r\n'
            'Origin: %s\r\n\r\n' % (m[1], ask, origin or 'http://' + m[1])).encode())
        self.data = b''
        while b'\r\n\r\n' not in self.data:
            self.more(5)
        head, self.data = self.data.split(b'\r\n\r\n', 1)
        want = base64.b64encode(hashlib.sha1((ask
            + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode()).digest())
        if want not in head:
            raise EOFError('no WebSocket')
        mine = os.urandom(16)
        self.put(b'\x01' + mine)
        k = hchacha(hchacha(key + key, mine), self.get(5))
        self.tx = Cipher(hchacha(k, b'aVim client key\0'))
        self.rx = Cipher(hchacha(k, b'aVim server key\0'))
        self.lines = {}
        self.epoch = None
        self.rows = []
        self.said = []
        self.looked = ''
        self.new = ''

    def more(self, seconds):
        if not select.select([self.sock], [], [], max(0, seconds))[0]:
            raise TimeoutError
        data = self.sock.recv(1 << 20)
        if not data:
            raise EOFError('closed')
        self.data += data

    def put(self, data):
        mask = os.urandom(4)
        n = len(data)
        head = bytes([0x82, 0x80 | n]) if n < 126 else bytes([0x82, 0xfe]) + struct.pack('>H', n)
        self.sock.sendall(head + mask + bytes(c ^ mask[i & 3] for i, c in enumerate(data)))

    def get(self, seconds):
        end = time.time() + seconds
        while True:
            d = self.data
            n = d[1] & 127 if len(d) > 1 else 0
            at = 2 + (2 if n == 126 else 8 if n == 127 else 0)
            if len(d) >= at and len(d) > 1:
                if n > 125:
                    n = int.from_bytes(d[2:at], 'big')
                if len(d) >= at + n:
                    self.data = d[at + n:]
                    if d[0] & 15 == 8:
                        raise EOFError('closed')
                    return d[at:at + n]
            self.more(end - time.time())

    def send(self, text):
        self.put(self.tx.seal(text.encode()))

    def take(self, seconds):
        text = self.rx.open(self.get(seconds)).decode()
        head, _, rest = text.partition('\n')
        if text[0] == 'T':
            self.rows = [r.split('\t') for r in rest.split('\n') if r]
        elif text[0] == 'F':
            f = [int(v) for v in head.split(' ')[1:]]
            if self.epoch != f[:2]:
                self.epoch = f[:2]
                self.lines = {}
            for r in rest.split('\n'):
                if r:
                    i, _, line = r.partition(' ')
                    self.lines[int(i)] = line
            self.lines = {i: s for i, s in self.lines.items() if f[3] <= i < f[4]}
        elif text[0] in 'DLVC':
            self.looked = text.replace('\0', '|')
        elif text[0] != 'P':
            self.said.append(head)
            if text[0] == 'N':
                self.new = head[2:]

    def text(self):
        return '\n'.join(re.sub('\x01.{14}|[\x02-\x04]', '', self.lines[i]) for i in sorted(self.lines))

    def until(self, test, seconds=15):
        end = time.time() + seconds
        while not test():
            try:
                self.take(end - time.time())
            except TimeoutError:
                return False
        return True


# Do what the lines of the step file say.  Writes "ok" or what went wrong to the
# same file with ".out" added.
#   send {message}	a message of the page
#   screen {pattern}	wait for it on the screen of the agent
#   rows {pattern}	wait for it in the table of the sessions
#   said {pattern}	wait for a message that is not one of those
#   looked {pattern}	wait for the changes, a directory or a file, "|" is a NUL
#   "{new}" is the number of the session that was created last.
#   gone		wait for the end of the connection
#   stranger		try to get in without the key, and from another site
def client():
    url, name = sys.argv[2:4]
    result = 'ok'
    page = None
    with open(name) as f:
        steps = f.read().splitlines()
    try:
        for step in steps:
            word, _, arg = step.partition(' ')
            if word == 'stranger':
                for bad in ({'key': os.urandom(16)}, {'origin': 'http://example.com'}):
                    try:
                        other = Page(url, **bad)
                        other.send('OPEN 1 0 0 0')
                        other.take(5)
                        raise ValueError('a stranger got in')
                    except (EOFError, ConnectionError):
                        pass
                continue
            if page is None:
                page = Page(url)
            arg = arg.replace('\\n', '\n').replace('\\r', '\r').replace('{new}', page.new)
            if word == 'send':
                page.said = []
                page.looked = ''
                page.send(arg)
                continue
            if word == 'gone':
                try:
                    page.until(lambda: False, 10)
                    raise ValueError('still connected')
                except (EOFError, ConnectionError):
                    continue
            what = {'screen': page.text,
                    'rows': lambda: '\n'.join('\t'.join(r) for r in page.rows),
                    'looked': lambda: page.looked,
                    'said': lambda: '\n'.join(page.said)}[word]
            if not page.until(lambda: re.search(arg, what())):
                raise ValueError('no %r in %r' % (arg, what()))
    except Exception as e:
        result = '%s: %s %s' % (step, type(e).__name__, e)
    with open(name + '.tmp', 'w') as f:
        f.write(result + '\n')
    os.rename(name + '.tmp', name + '.out')


if __name__ == '__main__':
    {'harness': harness, 'client': client}[sys.argv[1]]()

# vim: expandtab shiftwidth=4 foldmethod=marker
