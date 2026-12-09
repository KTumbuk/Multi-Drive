import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:multidrive/core/errors/app_exceptions.dart';
import 'package:multidrive/features/file_explorer/data/google_drive_files_api_client.dart';
import 'package:multidrive/features/file_explorer/domain/drive_file_item.dart';
import 'package:multidrive/features/file_explorer/domain/file_transfer_state.dart';
import 'package:path/path.dart' as p;

void main() {
  group('GoogleDriveFilesApiClient (Drive API v3)', () {
    test('lists root, subfolder, sharedWithMe, and escaped search queries with pagination', () async {
      final capturedQueries = <String>[];
      final capturedPageTokens = <String?>[];

      final mockHttp = MockClient((request) async {
        expect(
          request.headers[HttpHeaders.authorizationHeader],
          equals('Bearer tok-123'),
        );
        expect(request.url.path, equals('/drive/v3/files'));
        capturedQueries.add(request.url.queryParameters['q'] ?? '');
        capturedPageTokens.add(request.url.queryParameters['pageToken']);

        return http.Response(
          jsonEncode(<String, Object?>{
            'nextPageToken': 'page-2-token',
            'files': <Object?>[
              <String, Object?>{
                'id': 'folder-1',
                'name': 'Tugas Kuliah',
                'mimeType': DriveFileItem.folderMimeType,
                'modifiedTime': '2026-11-20T10:00:00.000Z',
                'parents': <String>['root-id'],
                'capabilities': <String, Object?>{
                  'canRename': true,
                  'canMoveItemWithinDrive': true,
                  'canTrash': true,
                  'canAddChildren': true,
                  'canDownload': false,
                },
              },
              <String, Object?>{
                'id': 'doc-1',
                'name': 'Laporan.pdf',
                'mimeType': 'application/pdf',
                'size': '20480',
                'modifiedTime': '2026-11-21T12:30:00.000Z',
                'parents': <String>['root-id'],
                'shared': true,
                'capabilities': <String, Object?>{
                  'canRename': true,
                  'canMoveItemWithinDrive': true,
                  'canTrash': true,
                  'canDownload': true,
                },
              },
            ],
          }),
          HttpStatus.ok,
        );
      });

      final api = GoogleDriveFilesApiClient(httpClient: mockHttp);

      final rootPage = await api.listFiles(
        accessToken: 'tok-123',
        driveId: 'drive-A',
        accountEmail: 'a@gmail.com',
      );
      expect(rootPage.nextPageToken, equals('page-2-token'));
      expect(rootPage.items.length, equals(2));
      expect(rootPage.items.first.isFolder, isTrue);
      expect(rootPage.items.first.compositeId, equals('drive-A::folder-1'));
      expect(rootPage.items.last.sizeBytes, equals(20480));
      expect(rootPage.items.last.capabilities.canDownload, isTrue);

      await api.listFiles(
        accessToken: 'tok-123',
        driveId: 'drive-A',
        accountEmail: 'a@gmail.com',
        folderId: 'folder-1',
        pageToken: 'page-2-token',
      );
      await api.listFiles(
        accessToken: 'tok-123',
        driveId: 'drive-A',
        accountEmail: 'a@gmail.com',
        sharedWithMe: true,
      );
      await api.listFiles(
        accessToken: 'tok-123',
        driveId: 'drive-A',
        accountEmail: 'a@gmail.com',
        searchQuery: r"John's \Notes",
      );

      expect(capturedQueries[0], equals("trashed = false and 'root' in parents"));
      expect(
        capturedQueries[1],
        equals("trashed = false and 'folder-1' in parents"),
      );
      expect(capturedPageTokens[1], equals('page-2-token'));
      expect(capturedQueries[2], equals('trashed = false and sharedWithMe = true'));
      expect(
        capturedQueries[3],
        equals(r"trashed = false and name contains 'John\'s \\Notes'"),
      );
    });

    test('createFolder, renameItem, moveItem, and moveToTrash send exact Drive v3 requests (never permanent DELETE)', () async {
      final recorded = <(String method, Uri uri, String body)>[];

      final mockHttp = MockClient((request) async {
        recorded.add((request.method, request.url, request.body));
        return http.Response(
          jsonEncode(<String, Object?>{
            'id': 'item-99',
            'name': 'Renamed',
            'mimeType': DriveFileItem.folderMimeType,
            'parents': <String>['dest-folder'],
            'trashed': request.body.contains('"trashed":true'),
            'capabilities': <String, Object?>{
              'canRename': true,
              'canMoveItemWithinDrive': true,
              'canTrash': true,
            },
          }),
          HttpStatus.ok,
        );
      });

      final api = GoogleDriveFilesApiClient(httpClient: mockHttp);

      await api.createFolder(
        accessToken: 'tok-1',
        driveId: 'd1',
        accountEmail: 'u@gmail.com',
        name: 'Folder Uji',
        parentFolderId: 'parent-1',
      );
      await api.renameItem(
        accessToken: 'tok-1',
        driveId: 'd1',
        accountEmail: 'u@gmail.com',
        fileId: 'item-99',
        newName: 'Renamed',
      );
      await api.moveItem(
        accessToken: 'tok-1',
        driveId: 'd1',
        accountEmail: 'u@gmail.com',
        fileId: 'item-99',
        newParentFolderId: 'dest-folder',
        previousParentIds: const <String>['old-parent'],
      );
      await api.moveToTrash(
        accessToken: 'tok-1',
        fileId: 'item-99',
      );

      // 1. Create folder
      expect(recorded[0].$1, equals('POST'));
      expect(recorded[0].$2.path, equals('/drive/v3/files'));
      expect(jsonDecode(recorded[0].$3), equals(<String, Object?>{
        'name': 'Folder Uji',
        'mimeType': DriveFileItem.folderMimeType,
        'parents': <String>['parent-1'],
      }));

      // 2. Rename
      expect(recorded[1].$1, equals('PATCH'));
      expect(recorded[1].$2.path, equals('/drive/v3/files/item-99'));
      expect(jsonDecode(recorded[1].$3), equals(<String, Object?>{'name': 'Renamed'}));

      // 3. Move
      expect(recorded[2].$1, equals('PATCH'));
      expect(recorded[2].$2.queryParameters['addParents'], equals('dest-folder'));
      expect(recorded[2].$2.queryParameters['removeParents'], equals('old-parent'));

      // 4. Trash (MUST be PATCH {trashed: true}, NEVER DELETE)
      expect(recorded[3].$1, equals('PATCH'));
      expect(recorded[3].$2.path, equals('/drive/v3/files/item-99'));
      expect(jsonDecode(recorded[3].$3), equals(<String, Object?>{'trashed': true}));
    });

    test('performs real streaming resumable upload, binary download, and Workspace export over HTTP', () async {
      final tempDir = await Directory.systemTemp.createTemp('multidrive_http_');
      addTearDown(() => tempDir.delete(recursive: true));

      final receivedUploadBytes = <int>[];
      late String capturedInitMeta;
      late String capturedExportMime;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final baseUri = Uri.parse('http://127.0.0.1:${server.port}');

      server.listen((request) async {
        if (request.method == 'POST' &&
            request.uri.path == '/upload/drive/v3/files') {
          expect(request.uri.queryParameters['uploadType'], equals('resumable'));
          capturedInitMeta = await utf8.decoder.bind(request).join();
          request.response.statusCode = HttpStatus.ok;
          request.response.headers.set(
            'location',
            '$baseUri/upload-session/abc123',
          );
          await request.response.close();
          return;
        }
        if (request.method == 'PUT' &&
            request.uri.path == '/upload-session/abc123') {
          await for (final chunk in request) {
            receivedUploadBytes.addAll(chunk);
          }
          request.response.statusCode = HttpStatus.ok;
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode(<String, Object?>{
              'id': 'uploaded-id-1',
              'name': 'sample.txt',
              'mimeType': 'text/plain',
              'size': receivedUploadBytes.length.toString(),
              'parents': <String>['target-folder'],
            }),
          );
          await request.response.close();
          return;
        }
        if (request.method == 'GET' &&
            request.uri.path == '/drive/v3/files/bin-1' &&
            request.uri.queryParameters['alt'] == 'media') {
          final bytes = utf8.encode('BINARY_DRIVE_CONTENT_12345');
          request.response.statusCode = HttpStatus.ok;
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
          await request.response.close();
          return;
        }
        if (request.method == 'GET' &&
            request.uri.path == '/drive/v3/files/gdoc-1/export') {
          capturedExportMime = request.uri.queryParameters['mimeType'] ?? '';
          final bytes = utf8.encode('%PDF-1.7-MOCK-EXPORT');
          request.response.statusCode = HttpStatus.ok;
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final api = GoogleDriveFilesApiClient(
        apiBaseUri: baseUri,
        uploadBaseUri: baseUri,
      );
      addTearDown(api.dispose);

      // 1. Resumable upload with progress; verify source file remains untouched.
      final sourceFile = File(p.join(tempDir.path, 'sample.txt'));
      final sourceText = 'Multi Drive real upload payload ' * 500;
      await sourceFile.writeAsString(sourceText);

      final uploadProgress = <int>[];
      final uploaded = await api.uploadFile(
        accessToken: 'tok-upload',
        driveId: 'd1',
        accountEmail: 'a@gmail.com',
        localFile: sourceFile,
        fileName: 'sample.txt',
        mimeType: 'text/plain',
        parentFolderId: 'target-folder',
        onProgress: (sent, total) => uploadProgress.add(sent),
      );

      expect(uploaded.fileId, equals('uploaded-id-1'));
      expect(utf8.decode(receivedUploadBytes), equals(sourceText));
      expect(jsonDecode(capturedInitMeta), equals(<String, Object?>{
        'name': 'sample.txt',
        'parents': <String>['target-folder'],
      }));
      expect(uploadProgress.last, equals(sourceText.length));
      expect(await sourceFile.exists(), isTrue);

      // 2. Binary download into destination file (atomic .part replacement).
      final downloadDest = File(p.join(tempDir.path, 'downloaded.bin'));
      final downloadProgress = <int>[];
      await api.downloadBinaryFile(
        accessToken: 'tok-dl',
        fileId: 'bin-1',
        destinationFile: downloadDest,
        onProgress: (received, total) => downloadProgress.add(received),
      );
      expect(
        await downloadDest.readAsString(),
        equals('BINARY_DRIVE_CONTENT_12345'),
      );
      expect(
        await File('${downloadDest.path}.multidrive.part').exists(),
        isFalse,
      );
      expect(downloadProgress.last, equals(26));

      // 3. Google Workspace export.
      final exportDest = File(p.join(tempDir.path, 'exported.pdf'));
      await api.exportGoogleWorkspaceFile(
        accessToken: 'tok-exp',
        fileId: 'gdoc-1',
        exportMimeType: 'application/pdf',
        destinationFile: exportDest,
      );
      expect(capturedExportMime, equals('application/pdf'));
      expect(await exportDest.readAsString(), equals('%PDF-1.7-MOCK-EXPORT'));

      // 4. Cancelled download preserves pre-existing destination file untouched.
      final existingDest = File(p.join(tempDir.path, 'keep_me.bin'));
      await existingDest.writeAsString('ORIGINAL_CONTENT');
      final cancelToken = TransferCancelToken()..cancel();
      await expectLater(
        api.downloadBinaryFile(
          accessToken: 'tok-dl',
          fileId: 'bin-1',
          destinationFile: existingDest,
          cancelToken: cancelToken,
        ),
        throwsA(isA<FileTransferCancelledException>()),
      );
      expect(await existingDest.readAsString(), equals('ORIGINAL_CONTENT'));
    });

    test('maps 403 insufficientPermissions to scope reauth and cannotDownloadFile to DrivePermissionException', () async {
      final mockHttp = MockClient((request) async {
        if (request.url.path.contains('scope-fail')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'error': <String, Object?>{
                'code': 403,
                'errors': <Object?>[
                  <String, Object?>{'reason': 'insufficientPermissions'},
                ],
              },
            }),
            HttpStatus.forbidden,
          );
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'error': <String, Object?>{
              'code': 403,
              'errors': <Object?>[
                <String, Object?>{'reason': 'cannotDownloadFile'},
              ],
            },
          }),
          HttpStatus.forbidden,
        );
      });

      final api = GoogleDriveFilesApiClient(httpClient: mockHttp);

      await expectLater(
        api.renameItem(
          accessToken: 'tok',
          driveId: 'd1',
          accountEmail: 'a@gmail.com',
          fileId: 'scope-fail',
          newName: 'New',
        ),
        throwsA(
          isA<OAuthAuthorizationRevokedException>().having(
            (e) => e.code,
            'code',
            'insufficient_oauth_scope',
          ),
        ),
      );

      await expectLater(
        api.moveToTrash(
          accessToken: 'tok',
          fileId: 'perm-fail',
        ),
        throwsA(isA<DrivePermissionException>()),
      );
    });
  });
}
