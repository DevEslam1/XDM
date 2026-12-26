import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dmx/core/services/logging_service.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';

import '../utils/crypto_utils.dart';

class RemoteApiService {
  /// Fallback port used when parsing legacy single-line token files.
  /// Active server binds dynamically to port 0 (ephemeral).
  static const int _port = 37129;
  static HttpServer? _server;
  static String? _bearerToken;
  static String? _cachedTokenFilePath;

  /// Currently bound loopback port, or `0` if not running.
  static int get activePort => _server?.port ?? 0;

  /// Currently active bearer token, or `null` if not running.
  static String? get activeToken => _bearerToken;

  static bool _allowLan = false;

  /// Whether the embedded Remote API HTTP server is currently running.
  static bool get isRunning => _server != null;

  /// Whether the currently running server accepts LAN connections.
  static bool get isLanEnabled => _allowLan;

  /// Returns non-loopback IPv4 addresses of local network interfaces (Wi-Fi/LAN).
  static Future<List<String>> getLocalLanIps() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final ips = <String>[];
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && addr.address.isNotEmpty) {
            ips.add(addr.address);
          }
        }
      }
      return ips;
    } catch (_) {
      return const [];
    }
  }

  static const _tokenFileName = '.xdm_remote_token';
  // FIX-7.3: Rate limiting state. Timestamps are appended in non-decreasing
  // order, so a Queue lets us drop expired entries from the front in O(k)
  // without the per-request O(n) allocation/GC churn of List.removeWhere.
  static final Map<String, Queue<int>> _requestTimestampsByIp =
      <String, Queue<int>>{};
  static const int _maxRequestsPerMinute = 120;
  static const int _maxTrackedIps = 256;
  static const int _maxRequestSize = 65536;

  static bool _checkRateLimit(String clientIp) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final oneMinAgo = now - 60000;
    if (_requestTimestampsByIp.length > _maxTrackedIps) {
      _requestTimestampsByIp.removeWhere((_, q) {
        while (q.isNotEmpty && q.first < oneMinAgo) {
          q.removeFirst();
        }
        return q.isEmpty;
      });
    }
    final queue =
        _requestTimestampsByIp.putIfAbsent(clientIp, () => Queue<int>());
    while (queue.isNotEmpty && queue.first < oneMinAgo) {
      queue.removeFirst();
    }
    if (queue.length >= _maxRequestsPerMinute) {
      return false;
    }
    queue.add(now);
    return true;
  }

  /// Path to the token file (app support directory).
  static Future<String> _tokenFilePath() async {
    if (_cachedTokenFilePath != null) return _cachedTokenFilePath!;
    String dir;
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null) {
        dir = p.join(appData, 'xdm');
      } else {
        dir = (await getApplicationSupportDirectory()).path;
      }
    } else if (Platform.isLinux || Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home != null) {
        dir = p.join(home, '.config', 'xdm');
      } else {
        dir = (await getApplicationSupportDirectory()).path;
      }
    } else {
      dir = (await getApplicationSupportDirectory()).path;
    }

    final directory = Directory(dir);
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }

    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', ['700', dir]);
      } catch (e) {
        LoggingService.logger('RemoteApiService').info(
          '[RemoteApiService] chmod on token dir skipped: $e',
        );
      }
    } else {
      LoggingService.logger('RemoteApiService').fine(
        'Windows: token directory relies on user profile ACLs',
      );
    }

    _cachedTokenFilePath = p.join(dir, _tokenFileName);
    return _cachedTokenFilePath!;
  }

  static bool _isValidTaskId(String id) {
    if (id.isEmpty || id.length > 128) return false;
    if (RegExp(
      r'^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$',
    ).hasMatch(id)) {
      return true;
    }
    if (RegExp(r'^\d{10,20}_\d{1,10}$').hasMatch(id)) {
      return true;
    }
    return false;
  }

  /// Whether the remote API is enabled. Disabled by default for zero attack surface.
  static bool enabled = false;

  static Future<void> start({
    required Future<List<Map<String, dynamic>>> Function() getTasks,
    required Future<void> Function(String id) pauseTask,
    required Future<void> Function(String id) resumeTask,
    required Future<void> Function(String id) deleteTask,
    Future<String> Function(String url, {String? fileName})? addTask,
    bool allowLan = false,
  }) async {
    if (!enabled) {
      LoggingService.logger('RemoteApiService')
          .info('Remote API server is disabled by default.');
      return;
    }
    if (kIsWeb) {
      return;
    }

    _allowLan = allowLan;
    final bindAddress =
        allowLan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4;
    _bearerToken = _generateToken();

    try {
      // FIX(9): bind to port 0 so the OS assigns an ephemeral, guaranteed-free
      // port instead of a fixed port that a stray process could occupy. The
      // actual port is recorded in the token file for consumers.
      _server = await HttpServer.bind(bindAddress, 0);
      await _writeTokenFile(_bearerToken!, _server!.port);
    } catch (e) {
      // Bind failed (rare with port 0) — discover any live primary through
      // its token file and heartbeat it; if alive, piggyback on it.
      final primary = await _readRemoteInfo();
      if (primary != null && await _isPrimaryAlive(primary.$2)) {
        debugPrint(
            'Remote API: existing server on port ${primary.$2} is alive');
        return;
      }
      // No live primary — delete stale token file and retry bind
      try {
        await File(await _tokenFilePath()).delete();
      } catch (e) {
        LoggingService.logger('RemoteApiService').info(
          '[RemoteApiService] deleting stale token file failed: $e',
        );
      }
      try {
        _server = await HttpServer.bind(bindAddress, 0);
        await _writeTokenFile(_bearerToken!, _server!.port);
      } catch (retryError) {
        debugPrint('Remote API: retry bind also failed: $retryError');
        return;
      }
    }

    _server!.listen(
      (HttpRequest request) async {
        try {
          final path = request.uri.path;
          final method = request.method;

          request.response.headers.contentType = ContentType.json;

          // FIX SEC-2: Reject non-loopback client connections unless LAN mode is explicitly enabled
          if (!_allowLan &&
              request.connectionInfo != null &&
              !request.connectionInfo!.remoteAddress.isLoopback) {
            request.response.statusCode = 403;
            request.response.write(
              jsonEncode(
                  {'error': 'Forbidden: only loopback connections allowed'}),
            );
            await request.response.close();
            return;
          }

          // FIX S-4: DNS rebinding protection via Host header verification in loopback mode
          if (!_allowLan) {
            final hostHeader = (request.headers.value('host') ?? '').trim();
            final parsedHost = hostHeader.isEmpty
                ? ''
                : (Uri.tryParse('http://$hostHeader')?.host.toLowerCase() ??
                    hostHeader.toLowerCase());
            if (parsedHost.isNotEmpty &&
                parsedHost != 'localhost' &&
                parsedHost != '127.0.0.1' &&
                parsedHost != '::1') {
              request.response.statusCode = 403;
              request.response.write(
                jsonEncode({'error': 'Forbidden: invalid host header'}),
              );
              await request.response.close();
              return;
            }
          }

          // FIX-7.3: Request size limits
          if (request.contentLength > _maxRequestSize) {
            request.response.statusCode = 413;
            request.response.write(
              jsonEncode({'error': 'Payload Too Large'}),
            );
            await request.response.close();
            return;
          }

          // FIX-7.3: Per-IP rate limiting
          final clientIp =
              request.connectionInfo?.remoteAddress.address ?? 'unknown';
          if (!_checkRateLimit(clientIp)) {
            request.response.statusCode = 429;
            request.response.write(
              jsonEncode({'error': 'Too Many Requests'}),
            );
            await request.response.close();
            return;
          }

          // Embedded Web UI Dashboard — served without auth; token is entered
          // client-side and sent as Authorization: Bearer on /api/* calls.
          if ((path == '/' || path == '/index.html') && method == 'GET') {
            request.response.headers.contentType = ContentType.html;
            request.response.headers.set(
              'Content-Security-Policy',
              "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'",
            );
            request.response.headers.set('X-Frame-Options', 'DENY');
            request.response.headers.set('X-Content-Type-Options', 'nosniff');
            request.response.headers.set('Cache-Control', 'no-store');
            request.response.write(_dashboardHtml);
            await request.response.close();
            return;
          }

          // Health check — always allowed without auth
          if (path == '/api/health' && method == 'GET') {
            request.response.write(jsonEncode({'ok': true}));
            await request.response.close();
            return;
          }

          // Require bearer token for all other endpoints
          final authHeader = request.headers.value('authorization');
          if (authHeader == null || !authHeader.startsWith('Bearer ')) {
            request.response.statusCode = 401;
            request.response.write(
              jsonEncode({'error': 'Missing or invalid authorization header'}),
            );
            await request.response.close();
            return;
          }
          final token = authHeader.substring(7).trim();
          final expectedToken = _bearerToken;
          if (expectedToken == null || !timingSafeEqual(token, expectedToken)) {
            request.response.statusCode = 401;
            request.response.write(jsonEncode({'error': 'Invalid token'}));
            await request.response.close();
            return;
          }

          try {
            // Validate path to prevent path traversal attacks
            if (path.contains('..')) {
              request.response.statusCode = 400;
              request.response.write(jsonEncode({'error': 'Invalid path'}));
              await request.response.close();
              return;
            }

            if (path == '/api/tasks' && method == 'GET') {
              final tasks = await getTasks();
              request.response.write(jsonEncode(tasks));
            } else if (path == '/api/tasks' && method == 'POST') {
              if (addTask == null) {
                request.response.statusCode = 501;
                request.response.write(
                  jsonEncode({'error': 'Task creation not configured'}),
                );
              } else {
                final rawBody = await _readBoundedBody(request);
                if (rawBody == null) {
                  request.response.statusCode = 413;
                  request.response.write(
                    jsonEncode({'error': 'Payload Too Large'}),
                  );
                } else {
                  try {
                    final body = jsonDecode(rawBody);
                    if (body is! Map<String, dynamic>) {
                      request.response.statusCode = 400;
                      request.response.write(
                        jsonEncode({'error': 'Expected JSON object'}),
                      );
                    } else {
                      final url = (body['url'] as String? ?? '').trim();
                      final fileName = (body['fileName'] as String?)?.trim();
                      if (!_isValidRemoteUrl(url)) {
                        request.response.statusCode = 400;
                        request.response.write(
                          jsonEncode({'error': 'Invalid or unsupported URL'}),
                        );
                      } else {
                        final id = await addTask(url, fileName: fileName);
                        request.response.statusCode = 201;
                        request.response.write(jsonEncode({'ok': true, 'id': id}));
                      }
                    }
                  } catch (_) {
                    request.response.statusCode = 400;
                    request.response.write(
                      jsonEncode({'error': 'Malformed JSON body'}),
                    );
                  }
                }
              }
            } else if (path.startsWith('/api/tasks/') &&
                path.endsWith('/pause') &&
                method == 'POST') {
              final segments = path.split('/');
              if (segments.length != 5) {
                request.response.statusCode = 400;
                request.response.write(
                  jsonEncode({'error': 'Invalid path structure'}),
                );
              } else {
                final id = segments[3];
                if (!_isValidTaskId(id)) {
                  request.response.statusCode = 400;
                  request.response.write(
                    jsonEncode({'error': 'Invalid task ID'}),
                  );
                } else {
                  await pauseTask(id);
                  request.response.write(jsonEncode({'ok': true}));
                }
              }
            } else if (path.startsWith('/api/tasks/') &&
                path.endsWith('/resume') &&
                method == 'POST') {
              final segments = path.split('/');
              if (segments.length != 5) {
                request.response.statusCode = 400;
                request.response.write(
                  jsonEncode({'error': 'Invalid path structure'}),
                );
              } else {
                final id = segments[3];
                if (!_isValidTaskId(id)) {
                  request.response.statusCode = 400;
                  request.response.write(
                    jsonEncode({'error': 'Invalid task ID'}),
                  );
                } else {
                  await resumeTask(id);
                  request.response.write(jsonEncode({'ok': true}));
                }
              }
            } else if (path.startsWith('/api/tasks/') &&
                path.endsWith('/delete') &&
                method == 'DELETE') {
              final segments = path.split('/');
              if (segments.length != 5) {
                request.response.statusCode = 400;
                request.response.write(
                  jsonEncode({'error': 'Invalid path structure'}),
                );
              } else {
                final id = segments[3];
                if (!_isValidTaskId(id)) {
                  request.response.statusCode = 400;
                  request.response.write(
                    jsonEncode({'error': 'Invalid task ID'}),
                  );
                } else {
                  await deleteTask(id);
                  request.response.write(jsonEncode({'ok': true}));
                }
              }
            } else {
              request.response.statusCode = 404;
              request.response.write(jsonEncode({'error': 'Not found'}));
            }
          } catch (e) {
            request.response.statusCode = 500;
            request.response.write(jsonEncode({'error': 'Internal server error'}));
          }
          try {
            await request.response.close();
          } catch (e) {
            LoggingService.logger('RemoteApiService').info(
              '[RemoteApiService] closing response failed: $e',
            );
          }
        } catch (outerError) {
          debugPrint('Remote API request listener error: $outerError');
          try {
            await request.response.close();
          } catch (e) {
            LoggingService.logger('RemoteApiService').info(
              '[RemoteApiService] closing response failed: $e',
            );
          }
        }
      },
      onError: (Object err) {
        debugPrint('Remote API server stream error: $err');
      },
    );
  }

  static String _generateToken() {
    final rand = Random.secure();
    final bytes = List<int>.generate(32, (_) => rand.nextInt(256));
    return base64Url.encode(bytes);
  }

  static final Lock _tokenFileLock = Lock();

  // FIX-S3: Token file management with permission restrictions
  static Future<void> _writeTokenFile(String token, int port) async {
    return _tokenFileLock.synchronized(() async {
      try {
        final path = await _tokenFilePath();
        // Format matches single_instance_service: "<token>\n<port>".
        await File(path).writeAsString('$token\n$port');
        if (!Platform.isWindows) {
          try {
            await Process.run('chmod', ['600', path]);
          } catch (e) {
            LoggingService.logger('RemoteApiService').info(
              '[RemoteApiService] chmod on token file skipped: $e',
            );
          }
        } else {
          // FIX: Document Windows limitation — token file is user-profile scoped
          LoggingService.logger('RemoteApiService').fine(
            'Windows: token file relies on user profile ACLs',
          );
        }
      } catch (e) {
        debugPrint('Remote API: failed to write token file: $e');
      }
    });
  }

  /// Reads (token, port) from the token file, falling back to the fixed
  /// [_port] for legacy single-line files.
  static Future<(String, int)?> _readRemoteInfo() async {
    try {
      final path = await _tokenFilePath();
      if (!await File(path).exists()) return null;
      final contents = (await File(path).readAsString()).trim();
      if (contents.isEmpty) return null;
      final lines = contents.split('\n');
      final token = lines.first.trim();
      if (token.isEmpty) return null;
      int port = _port;
      if (lines.length >= 2) {
        final parsed = int.tryParse(lines[1].trim());
        if (parsed != null && parsed > 0) port = parsed;
      }
      return (token, port);
    } catch (e) {
      LoggingService.logger('RemoteApiService').info(
        '[RemoteApiService] reading token file failed, returning null: $e',
      );
      return null;
    }
  }

  /// TCP heartbeat: does something accept connections on [port]?
  static Future<bool> _isPrimaryAlive(int port) async {
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(seconds: 2),
      );
      await socket.close();
      return true;
    } catch (e) {
      LoggingService.logger('RemoteApiService').info(
        '[RemoteApiService] primary heartbeat probe failed: $e',
      );
      return false;
    }
  }

  static void stop() {
    _server?.close(force: true);
    _server = null;
    _bearerToken = null;
    _allowLan = false;
    _requestTimestampsByIp.clear();
    unawaited(_tokenFileLock.synchronized(() async {
      try {
        final tokenFile = await _tokenFilePath();
        final f = File(tokenFile);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }));
  }

  static Future<String?> _readBoundedBody(HttpRequest request) async {
    final chunks = <int>[];
    await for (final chunk in request) {
      chunks.addAll(chunk);
      if (chunks.length > _maxRequestSize) {
        return null;
      }
    }
    return utf8.decode(chunks);
  }

  static bool _isValidRemoteUrl(String url) {
    if (url.isEmpty || url.length > 8192) return false;
    final lower = url.toLowerCase();
    if (lower.startsWith('magnet:?')) return true;
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  static const String _dashboardHtml = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>XDM Remote Dashboard</title>
<style>
:root{--bg:#0d1117;--card:#161b22;--border:#30363d;--fg:#e6edf3;--muted:#8b949e;--accent:#58a6ff;--ok:#3fb950;--err:#f85149}
*{box-sizing:border-box;font-family:system-ui,-apple-system,Segoe UI,Roboto,sans-serif}
body{margin:0;background:var(--bg);color:var(--fg);padding:20px;max-width:960px;margin-inline:auto}
header{display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap;margin-bottom:20px}
h1{margin:0;font-size:1.3rem}
.card{background:var(--card);border:1px solid var(--border);border-radius:10px;padding:16px;margin-bottom:16px}
.row{display:flex;gap:8px;flex-wrap:wrap}
input{flex:1;min-width:200px;background:var(--bg);color:var(--fg);border:1px solid var(--border);border-radius:8px;padding:10px 12px;font-size:.95rem}
button{background:var(--accent);color:#0d1117;border:none;border-radius:8px;padding:10px 14px;font-weight:600;cursor:pointer}
button.sec{background:#21262d;color:var(--fg);border:1px solid var(--border)}
button.danger{background:var(--err);color:#fff}
.task{display:flex;justify-content:space-between;align-items:center;gap:12px;padding:12px 0;border-bottom:1px solid var(--border)}
.task:last-child{border-bottom:none}
.meta{font-size:.85rem;color:var(--muted);margin-top:4px}
.bar{height:6px;background:#21262d;border-radius:999px;overflow:hidden;margin-top:6px;width:240px;max-width:100%}
.bar>div{height:100%;background:var(--ok)}
.status{font-size:.85rem;color:var(--muted)}
</style>
</head>
<body>
<header><h1>XDM Remote Control</h1><span id="conn" class="status">Disconnected</span></header>
<div class="card">
  <div class="row">
    <input id="tok" type="password" placeholder="Bearer Token (from .xdm_remote_token)">
    <button onclick="saveTok()">Connect</button>
  </div>
</div>
<div class="card">
  <div class="row">
    <input id="url" type="url" placeholder="https://... or magnet:?xt=...">
    <button onclick="addTask()">Add Download</button>
  </div>
</div>
<div class="card"><div id="list" class="status">Enter token to view tasks.</div></div>
<script>
const S=sessionStorage;
const tokEl=document.getElementById('tok');
tokEl.value=S.getItem('xdm_tok')||'';
function hdr(){return {'Authorization':'Bearer '+(S.getItem('xdm_tok')||''),'Content-Type':'application/json'};}
function saveTok(){S.setItem('xdm_tok',tokEl.value.trim());refresh();}
async function addTask(){
  const u=document.getElementById('url').value.trim();
  if(!u)return;
  const r=await fetch('/api/tasks',{method:'POST',headers:hdr(),body:JSON.stringify({url:u})});
  if(r.ok){document.getElementById('url').value='';refresh();}
}
async function act(id,op,m){await fetch('/api/tasks/'+encodeURIComponent(id)+'/'+op,{method:m,headers:hdr()});refresh();}
function esc(s){return String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
async function refresh(){
  if(document.hidden||!S.getItem('xdm_tok'))return;
  try{
    const r=await fetch('/api/tasks',{headers:hdr()});
    if(!r.ok){document.getElementById('conn').textContent='Auth error ('+r.status+')';return;}
    document.getElementById('conn').textContent='Connected';
    const tasks=await r.json();
    const el=document.getElementById('list');
    if(!tasks.length){el.innerHTML='<div class="status">No downloads yet.</div>';return;}
    el.innerHTML=tasks.map(t=>{
      const pct=t.fileSize>0?Math.min(100,Math.round((t.downloadedBytes||0)*100/t.fileSize)):0;
      return '<div class="task"><div><strong>'+esc(t.fileName||t.id)+'</strong><div class="meta">'+esc(t.status)+' · '+pct+'%</div><div class="bar"><div style="width:'+pct+'%"></div></div></div><div class="row"><button class="sec" data-id="'+esc(t.id)+'" data-op="pause" data-m="POST">Pause</button><button class="sec" data-id="'+esc(t.id)+'" data-op="resume" data-m="POST">Resume</button><button class="danger" data-id="'+esc(t.id)+'" data-op="delete" data-m="DELETE">Delete</button></div></div>';
    }).join('');
  }catch(_){document.getElementById('conn').textContent='Offline';}
}
setInterval(refresh,2500);
document.getElementById('list').addEventListener('click',e=>{const b=e.target.closest('button[data-id]');if(b)act(b.dataset.id,b.dataset.op,b.dataset.m);});
document.addEventListener('visibilitychange',()=>{if(!document.hidden)refresh();});
if(S.getItem('xdm_tok'))refresh();
</script>
</body>
</html>''';
}
