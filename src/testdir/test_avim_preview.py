#!/usr/bin/env python3
#
# Used by test_avim_preview.vim, only needs what comes with Python.
#
#   test_avim_preview.py check {url} {directory}
#	ask the preview for all kinds of things, "directory" is the project
#   test_avim_preview.py html {url} {directory}
#	the same for an HTML file, and what the page hears of changes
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


def ask(path, method='GET', host=None, body=None, port=None, **headers):
    c = http.client.HTTPConnection(url.hostname, port or url.port, timeout=10)
    c.request(method, path, body, {'Host': host or '%s:%d' % (url.hostname, port or url.port), **{k.replace('_', '-'): v for k, v in headers.items()}})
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


def html():
    top = sys.argv[3]
    t = '/' + token
    where = ask(t + '/')[0].getheader('Location')
    same(t + '/v/0/web/page.html', where, 'start')
    a, text = ask(t + '/s/0/web/page.html')
    port, tab, there = text.decode().split()
    port = int(port)
    same((200, '1'), (a.status, there), 'site')
    same('0', ask(t + '/s/0/web/missing.html')[1].decode().split()[2], 'missing')
    same(415, ask(t + '/s/0/notes.md')[0].status, 'not HTML')
    policy = ask(where)[0].getheader('Content-Security-Policy')
    same(True, 'frame-src http://127.0.0.1:%d ' % port in policy, 'frame')
    same(False, 'frame-src' in ask(t + '/v/0/notes.md')[0].getheader('Content-Security-Policy'), 'frame')

    def get(path, **headers):
        a, text = ask(path, port=port, **headers)
        return a, text.decode('latin1')

    # The page, with one script more and nothing else.
    p = '/' + tab + '/'
    script = '<script src="%s.avim"></script>' % p
    a, text = get(p + 'web/page.html')
    same('<!DOCTYPE html>\n<!-- <head> -->\n<html a=">"><head>' + script + '<meta charset="latin1"><p>\xe9</p>\n', text, 'page')
    same('text/html', a.getheader('Content-Type'), 'encoding')
    cookie = a.getheader('Set-Cookie').split(';')[0]
    same(True, 'SameSite=Strict' in a.getheader('Set-Cookie') and 'HttpOnly' in a.getheader('Set-Cookie'), 'cookie')
    a, text = get(p + 'web/bare.htm')
    same((script + 'text\n', 'text/html; charset=utf-8'), (text, a.getheader('Content-Type')), 'bare')
    same(200, get(p + '.avim')[0].status, 'script')
    a, text = get(p + 'web/sub/')
    same((200, script + 'sub\n'), (a.status, text), 'directory')
    same(p + 'web/sub/', get(p + 'web/sub')[0].getheader('Location'), 'directory')
    a, text = get(p + 'web/missing.html')
    same((404, True), (a.status, script in text), 'missing')
    a, text = get(p + 'notes.md')
    same((404, True, False), (a.status, script in text, 'secret' in text), 'document')

    # What it uses.
    a, text = get(p + 'web/a.css?x=1')
    same((200, 'text/css', 'a{}\n'), (a.status, a.getheader('Content-Type'), text), 'style')
    same(200, get(p + 'shared/b%20c.js')[0].status, 'script')
    for path in ['.env', '.env.json', '.hidden/x.js', 'web/key.pem', '../secret.json', '%2e%2e/secret.json', '.git/x.json',
                 'web/out.json', 'web/env.json', 'web//a.css', 'web/noext']:
        same(404, get(p + path)[0].status, path)

    # With a slash at the start: the closest one, only for the page.
    get(p + 'web/page.html')
    page = 'http://127.0.0.1:%d%sweb/page.html' % (port, p)
    for path, want in {'/a.css': 'web/a.css', '/shared/b%20c.js?y': 'shared/b%20c.js?y', '/': 'web/sub/index.html'}.items():
        referer = page.replace('page.html', 'sub/index.html') if path == '/' else page
        same(p + want, get(path, Referer=referer)[0].getheader('Location'), path)
    same(p + 'web/a.css', get('/a.css', Cookie='x=y; ' + cookie)[0].getheader('Location'), 'cookie')
    for headers in [{}, {'Referer': 'http://evil.example/'}, {'Cookie': cookie[:-1]}, {'Referer': page.replace(tab, 'x' * 22)}]:
        same(404, get('/a.css', **headers)[0].status, str(headers))
    same(404, get('/.env', Referer=page)[0].status, 'hidden')

    # Parts of a video.
    for part, status, want in [('bytes=2-4', 206, '234'), ('bytes=7-', 206, '789'), ('bytes=-2', 206, '89'),
                               ('bytes=0-99', 206, '0123456789'), ('bytes=10-', 416, ''), ('bytes=x', 400, '')]:
        a, text = get(p + 'web/v.mp4', Range=part)
        same((status, want), (a.status, text), part)
    same('bytes 2-4/10', get(p + 'web/v.mp4', Range='bytes=2-4')[0].getheader('Content-Range'), 'range')

    # Nothing else, and not the other way around.
    same(404, get(p + 'web/a.css', Service_Worker='script')[0].status, 'service worker')
    same(405, get(p + 'web/a.css', method='POST')[0].status, 'method')
    same(403, get(p + 'web/a.css', host='evil.example')[0].status, 'host')
    same(404, get(t + '/d/0/notes.md')[0].status, 'token of the page')
    same(404, ask(p + 'web/a.css')[0].status, 'token of the site')

    # Changes in the files that were used, and in those that were not there.
    get(p + 'web/late.js')
    c = http.client.HTTPConnection(url.hostname, url.port, timeout=10)
    c.request('GET', where.replace('/v/', '/e/', 1) + '?tab=' + tab)
    stream = c.getresponse()

    def heard():
        while True:
            line = stream.readline().decode()
            if line.startswith('data: '):
                return line[6:].strip()

    def write(name):
        with open(os.path.join(top, name), 'a') as f:
            f.write(' \n')

    same('file', heard(), 'events')
    write('web/unused.css')
    for name in ['web/a.css', 'shared/b c.js', 'web/late.js', 'web/page.html']:
        write(name)
        same('file ' + name, heard(), 'events')
    os.remove(os.path.join(top, 'web/page.html'))
    same('gone web/page.html', heard(), 'events')
    c.close()
    same(404, ask(where.replace('/v/', '/e/', 1) + '?tab=' + 'x' * 22)[0].status, 'tab')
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


{'check': check, 'html': html, 'events': events}[sys.argv[1]]()
