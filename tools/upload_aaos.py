#!/usr/bin/env python3
"""Resumable, bounded Play upload for the already-built Moonfin AAOS AAB."""
import argparse
import base64
import hashlib
from pathlib import Path
import socket
import ssl
import time

import httplib2
from google.oauth2 import service_account
from google_auth_httplib2 import AuthorizedHttp
from googleapiclient.discovery import build
from googleapiclient.errors import HttpError
from googleapiclient.http import MediaFileUpload

PACKAGE = 'com.blazelink.moonfin.aaos'
TRACK = 'automotive:internal'
SCOPES = ['https://www.googleapis.com/auth/androidpublisher']


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--aab', type=Path, required=True)
    parser.add_argument('--sa', type=Path, required=True)
    parser.add_argument('--edit-id')
    parser.add_argument('--version-name', default='3.2.2')
    parser.add_argument('--version-code', type=int, default=30000172)
    parser.add_argument('--notes', default='Keep driver-display playback running when Moonfin is in the background.')
    args = parser.parse_args()
    assert args.aab.is_file(), 'AAB missing'
    digest = hashlib.sha256(args.aab.read_bytes()).hexdigest()
    creds = service_account.Credentials.from_service_account_file(str(args.sa), scopes=SCOPES)
    transport = httplib2.Http(timeout=300)
    # Google resumable uploads return 308 Resume Incomplete without Location.
    # httplib2 must return it to googleapiclient instead of following it.
    transport.follow_redirects = False
    http = AuthorizedHttp(creds, http=transport)
    svc = build('androidpublisher', 'v3', http=http, cache_discovery=False)
    edit = args.edit_id or svc.edits().insert(packageName=PACKAGE, body={}).execute()['id']
    print(f'edit_id={edit}', flush=True)
    try:
        listed = svc.edits().bundles().list(packageName=PACKAGE, editId=edit).execute().get('bundles', [])
        matching = next((b for b in listed if int(b.get('versionCode', 0)) == args.version_code), None)
        if matching:
            reported = (matching.get('sha256') or '').strip()
            assert not reported or reported.lower() == digest or reported == base64.b64encode(bytes.fromhex(digest)).decode(), 'existing edit has a different AAB hash'
            print(f'EXISTING_BUNDLE versionCode={args.version_code}', flush=True)
        else:
            media = MediaFileUpload(str(args.aab), mimetype='application/octet-stream', chunksize=8 * 1024 * 1024, resumable=True)
            request = svc.edits().bundles().upload(packageName=PACKAGE, editId=edit, media_body=media)
            response = None
            failures = 0
            while response is None:
                try:
                    status, response = request.next_chunk(num_retries=5)
                    failures = 0
                    if status:
                        print(f'UPLOAD_PROGRESS {int(status.resumable_progress)}/{status.total_size}', flush=True)
                except (TimeoutError, ConnectionError, socket.timeout, ssl.SSLError, httplib2.HttpLib2Error) as exc:
                    failures += 1
                    if failures > 5:
                        raise
                    print(f'UPLOAD_RETRY {failures}: {type(exc).__name__}', flush=True)
                    time.sleep(min(2 ** failures, 30))
                    listed = svc.edits().bundles().list(packageName=PACKAGE, editId=edit).execute().get('bundles', [])
                    if any(int(b.get('versionCode', 0)) == args.version_code for b in listed):
                        response = {'versionCode': args.version_code}
            assert int(response['versionCode']) == args.version_code, 'wrong uploaded version code'
            print(f'UPLOADED versionCode={args.version_code}', flush=True)
        release = {'name': args.version_name, 'status': 'completed', 'versionCodes': [str(args.version_code)]}
        if args.notes:
            release['releaseNotes'] = [{'language': 'en-US', 'text': args.notes}]
        svc.edits().tracks().update(packageName=PACKAGE, editId=edit, track=TRACK,
                                    body={'track': TRACK, 'releases': [release]}).execute()
        print(f'TRACK_SET track={TRACK} status=completed', flush=True)
        svc.edits().validate(packageName=PACKAGE, editId=edit).execute()
        print('VALIDATED ok', flush=True)
        svc.edits().commit(packageName=PACKAGE, editId=edit).execute()
        print(f'SUCCESS: {PACKAGE} versionCode {args.version_code} ({args.version_name}) -> {TRACK} [completed]', flush=True)
    except HttpError as exc:
        print(f'UPLOAD_FAILED status={exc.resp.status} edit_id={edit}', flush=True)
        print(exc.content.decode(), flush=True)
        raise
    except Exception as exc:
        print(f'UPLOAD_INTERRUPTED edit_id={edit}: {type(exc).__name__}: {exc}', flush=True)
        raise


if __name__ == '__main__':
    main()
