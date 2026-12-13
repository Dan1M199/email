# Paper Mail notification deployment

## Signing

1. In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list), use the app's existing team and explicit App ID `com.emaildan.dan`. Register `com.emaildan.dan.PaperMailNotificationService` and `com.emaildan.dan.PaperMailNotificationContent` as explicit App IDs on that team.
2. [Register an App Group](https://developer.apple.com/help/account/identifiers/register-an-app-group/) named `group.com.emaildan.dan`. Assign it to all three IDs. All three entitlements files use Keychain Sharing with `$(AppIdentifierPrefix)com.emaildan.dan.shared`. Keep the same App ID prefix as the original installation for token migration.
3. [Enable capabilities](https://developer.apple.com/help/account/identifiers/enable-app-capabilities/). Enable Push Notifications on the app, Communication Notifications and Time Sensitive Notifications on the app and notification service, and App Groups on all three. Background Modes → Remote notifications is set in the app plist. Select the same team for the app, both extensions and PaperMailShared in Xcode. Refresh profiles or use automatic signing. Check the signed app's aps-environment against PMEnvironment. Debug defaults to development and Release to production. Override APNS_ENVIRONMENT for custom signing configurations.
4. In [Keys](https://developer.apple.com/help/account/keys/create-a-private-key), create an Apple Push Notifications service (APNs) signing key for the app topic and desired environment. Record its Key ID and your Team ID from Membership. Download the .p8 once. Use separate deployments for environment-specific credentials. Never put this file in the app, image or Git.

## Backend

Mount the key read-only at `/run/secrets/paper-mail-apns.p8` in the **worker**. Restrict permissions to the worker user, e.g. mode 0400 with matching owner. Set these environment variables in addition to the existing backend secrets.

```dotenv
APPLE_BUNDLE_ID=com.emaildan.dan
APNS_KEY_FILE=/run/secrets/paper-mail-apns.p8
APNS_KEY_ID=<Apple Key ID>
APNS_TEAM_ID=<Membership Team ID>
APNS_REGULAR_SOUND=default
APNS_PRIORITY_SOUND=default
```

Keep TOKEN_VAULT_KEY stable and identical in the API and worker. Configure ANTHROPIC_API_KEY and AI_MODEL_FAST for a model your account supports with structured outputs. With no classification key, only messages already classified upstream can generate alerts. The new classifier sends sender, subject and up to 4,000 characters of unquoted text to the configured model. Leave APNS_KEY_FILE unset to disable the entire push loop.

From backend/ with the host's virtual environment activated, run:

```sh
python -m pip install -r requirements.txt
alembic upgrade head
```

Restart the HTTPS API and the existing `python -m app.worker` process. Route /devices and /devices/* as well as /v1/* to the API. Do not log registration bodies, authorization headers, APNs device paths or .p8 contents. Allow outbound HTTPS with HTTP/2 to api.sandbox.push.apple.com and api.push.apple.com on port 443. Use the HTTPS backend URL in the app. No push key is needed by the API process.

## Smoke test

Install the signed app on an iPhone, opt in via Settings → Notifications, and check the device registers. Test new urgent mail, a muted account, a VIP, and a newsletter in All new mail. Check grouping, protected previews, a reply with signature, snooze and removal after reading on another device. One-click unsubscribe requires a supported HTTPS List-Unsubscribe-Post header. Other messages show a retry notice instead of blindly following a link. Silent delivery depends on iOS scheduling.

Debug → Settings → Notifications → Send test notification… exercises the shared formatter without a backend. Sample messages never send replies. The six Tests/Push/*.apns files use the DEBUG-only key of successive bytes 00 through 1f. Use `xcrun simctl push booted com.emaildan.dan Tests/Push/NEEDS_REPLY.apns` from the repository root. Simulator-injected pushes may bypass service processing, so use the debug menu to check formatted alerts. Test transport and actual service invocation on a signed phone.
