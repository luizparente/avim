#!/usr/bin/env python3
#
# Used by test_avim_preview.vim, only needs what comes with Python.
#
#   test_avim_preview.py check {url} {directory}
#	ask the preview for all kinds of things, "directory" is the project
#   test_avim_preview.py events {url} {output file}
#	what an open page does: write down what the server tells it

import http.client
import os
import re
import sys
import time
from urllib.parse import urlsplit

url = urlsplit(sys.argv[2])
token = url.path.strip('/')


def ask(path, method='GET', host=None, body=None, **headers):
    c = http.client.HTTPConnection(url.hostname, url.port, timeout=10)
    c.request(method, path, body, {'Host': host or url.netloc, **{k.replace('_', '-'): v for k, v in headers.items()}})
    answer = c.getresponse()
    text = answer.read()
    c.close()
    return answer, text


def same(want, got, what=''):
    if want != got:
        raise AssertionError('%s: expected %r but got %r' % (what, want, got))


def check():
    top = sys.argv[3]
    t = '/' + token

    # The start goes to the file that was asked for, with its name quoted.
    a, _ = ask(t + '/')
    same(302, a.status, 'start')
    same(t + '/v/0/docs/a%20%C3%A9%23.md', a.getheader('Location'), 'start')
    page, text = ask(a.getheader('Location'))
    same(200, page.status, 'page')
    policy = page.getheader('Content-Security-Policy')
    nonce = re.search("script-src 'nonce-([^']+)'", policy).group(1)
    same(2, text.count(b'nonce="' + nonce.encode() + b'"'), 'scripts')
    same([], re.findall(rb'{{[a-z.]+}}', text), 'parts that are missing')
    for part in ["default-src 'none'", "img-src 'self' data:;", "connect-src 'self'", "frame-ancestors 'none'"]:
        same(True, part in policy, part)
    same(True, 'https:' in ask(a.getheader('Location') + '?remote=1')[0].getheader('Content-Security-Policy'), 'remote')

    # Only this computer, and only who knows the token.
    same(403, ask(t + '/', host='evil.example:%d' % url.port)[0].status, 'host')
    same(403, ask(t + '/', host='127.0.0.1.evil.example')[0].status, 'host')
    same(302, ask(t + '/', host='localhost:1234')[0].status, 'tunnel')
    for path in ['/', '/x/', '/' + token[:-1] + '/', '/v/0/docs/plain.md', t, t + '/v', t + '/x/0/top.md',
                 t + '/d/1/top.md', t + '/d/-1/top.md', t + '/d/0', t + '/d/0/']:
        same(404, ask(path)[0].status, path)
    same(405, ask(t + '/', method='PUT')[0].status, 'method')

    # The text of documents, and nothing that is not one.
    a, text = ask(t + '/d/0/docs/a%20%C3%A9%23.md')
    same((200, '# Café\n'.encode()), (a.status, text), 'document')
    same('nosniff', a.getheader('X-Content-Type-Options'), 'document')
    same(True, len(a.getheader('X-File')) > 10, 'document')
    same(200, ask(t + '/d/0/DIAGRAM.MMD')[0].status, 'document')
    same(415, ask(t + '/d/0/main.c')[0].status, 'not a document')
    for path in ['missing.md', 'dir.md', 'out.md', 'outdir/secret.md', '../secret.md', '%2e%2e/secret.md',
                 'docs/%2e%2e%2f%2e%2e%2fsecret.md', '.git/x.md', 'docs//plain.md', './top.md', 'a%00.md', 'a%zz.md',
                 top.lstrip('/') + '-out/secret.md']:
        same(404, ask(t + '/d/0/' + path)[0].status, path)

    # Images.
    a, text = ask(t + '/f/0/docs/x.svg')
    same((200, 'image/svg+xml', b'<svg/>\n'), (a.status, a.getheader('Content-Type'), text), 'image')
    same(True, 'sandbox' in a.getheader('Content-Security-Policy'), 'image')
    for path in ['main.c', 'top.md', 'link.png', 'missing.png']:
        same(404, ask(t + '/f/0/' + path)[0].status, path)

    a, text = ask(t + '/mermaid.js')
    same((200, True), (a.status, len(text) > 1000000), 'mermaid')

    # The colors of code.  Only the page can ask for them.
    code = 'python\t2\nx = "é😀" # a\n\nnosuchlanguage\t1\nx\n../../x\t1\ny\nc\t1\nint x;\nvim\t0\nsh\t1\n# c\n'.encode()
    origin = 'http://' + url.netloc
    a, text = ask(t + '/color', 'POST', body=code, Origin=origin)
    same((200, '4 5s 1 3c\n\n\n\n3t\n3c\n'), (a.status, text.decode()), 'colors')
    same(403, ask(t + '/color', 'POST', body=code)[0].status, 'no origin')
    same(403, ask(t + '/color', 'POST', body=code, Origin='http://evil.example')[0].status, 'origin')
    same(413, ask(t + '/color', 'POST', body=b'', Origin=origin, Content_Length='9999999')[0].status, 'size')
    print('ok')


def events():
    out = open(sys.argv[3], 'w', buffering=1)
    where = ask(url.path)[0].getheader('Location')
    while where:
        c = http.client.HTTPConnection(url.hostname, url.port, timeout=30)
        c.request('GET', where.replace('/v/', '/e/', 1))
        answer = c.getresponse()
        print('open ' + where.replace(token, 'T'), file=out)
        where = ''
        for line in answer:
            line = line.decode().strip()
            if line.startswith('data: '):
                # What the file is like is different each time.
                print(re.sub(r'^file .*', 'file', line[6:]).replace(token, 'T').strip(), file=out)
            if line.startswith('data: go '):
                where = line[9:]
                break
        c.close()
    print('closed', file=out)


{'check': check, 'events': events}[sys.argv[1]]()
