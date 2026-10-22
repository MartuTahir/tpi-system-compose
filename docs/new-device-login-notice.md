# New-device login notice: how it works and how to test it end to end

Taiga US 9231 ("notice when someone logs in from a new device or place"). Test task: Taiga 9249.
This page lists what must be true in the deployed stack and gives the procedure and the evidence to keep.

## How it works

```
login (after the second factor)
  -> users-service: LoginHistoryService compares the browser and OS family and the place with the
     rows of `login_history` from the last 30 days
  -> new device or place: EMAIL_NEW_DEVICE_LOGIN goes through the transactional outbox to
     the `notifications.events` topic
  -> notifications-service: renders `new-device-login.html`, writes a `mail_log` row, sends through SMTP
  -> the user's inbox
```

What counts as a new device or place (users-service, `LoginHistoryService`):

- **Device** = browser family plus operating system family, read from the `User-Agent` only. Browsers:
  Edge, Opera, Firefox, Chrome, Safari. Systems: Windows, iOS, Mac OS X, Android, Linux. A second Chrome
  window, an incognito window or another Chrome version on the same system is the **same** device. Chrome
  and Firefox on the same computer are **different** devices. A `User-Agent` that matches none of them
  (curl, a script) always counts as new, so it alerts on every login.
- **Place** = country plus city of the IP, from the GeoIP database. With no database, or a private or
  Docker IP, the place is unknown and never counts as new, so only the device can trigger the notice.
- **Silent baseline:** an account with no login in the last 30 days (including its very first login)
  never alerts. Do a baseline login first.
- No IP, or a magic-link or invitation login, never alerts.
- A failure while recording the history or the notice never fails the login.
- Trusted devices (DEC-56, "skip the second factor") are independent: they decide whether the second
  factor is asked, not whether the notice is sent.

## Preconditions

All of them must hold, or the test fails for a reason unrelated to the feature.

| # | Condition | How to check on the server | If it fails |
|---|---|---|---|
| 1 | users-service is **2.1.0 or later**. The feature is not in `2.0.0`, which is the tag pinned in `.env.server.example` | `docker inspect users-service --format '{{.Config.Image}}'` | Deploy a newer users image |
| 2 | The flag is on | `docker exec users-service env \| grep USERS_LOGIN_HISTORY_ALERTS_ENABLED` prints `=true` | Set it in `config/users-service.env` (it is `false` by default) and recreate users-service |
| 3 | The notifications layer runs and its image has the `EMAIL_NEW_DEVICE_LOGIN` template | `docker ps --filter name=notifications-service`; the template is in tpi-notifications `develop` since PR #274 (merge `18592d66`). The image pinned in `.env.server.example` (`tpi-notifications:c1d020b-platform`) predates it, so rebuild it from `18592d66` or later | Deploy notifications first: without the template the event ends in `mail.events.dlt` as `UNKNOWN_TEMPLATE` and no mail is sent |
| 4 | Mail goes where you can read it | SMTP is Brevo by default (real inbox, `MAIL_USERNAME` and `MAIL_PASSWORD` in the server `.env`). Mailpit only receives mail if `MAIL_HOST: mailpit` and `MAIL_PORT: "1025"` are enabled in `docker-compose.notifications.yml` | Use a test address you control, or switch to Mailpit |
| 5 | A test account that is ACTIVE, whose address you can read | | Do not use a real student |

Turn the flag on only after 1 and 3 hold: with the flag on and no template, every new-device login
leaves a failed event in the DLT.

## Procedure

Use one test account. Keep the browser or device you use for each step.

1. **Baseline (expected: no notice).** Log in from browser A (for example Chrome on Windows). Note the
   time. An account with no login history in 30 days never alerts, so no notice arrives.
2. **Case 1, new device (expected: notice).** Log in from a different browser or operating system
   family: for example Firefox on the same computer, or Chrome on Android. Within about a minute the
   address receives **"Nuevo inicio de sesion en tu cuenta"** with the name, the date and time, the
   device (for example `Firefox en Windows`) and, only if the place is known, the place.
3. **Case 2, known device (expected: no notice).** Log in again from the browser of step 2 (or of
   step 1). Wait at least 3 minutes. No notice arrives.
4. **Case 3, the login never breaks.** It is covered by `NewDeviceLoginIT` in tpi-users (a failing outbox
   write does not fail the login), so it is not repeated by hand.

Do not confuse the notice with the code mail ("Tu codigo de acceso"): each login with a second factor
sends one. Count mails per address: more than 5 in 10 minutes are refused (`RECIPIENT_QUOTA`), so space the
test logins out.

## Evidence to keep (attach to Taiga 9249)

For each of the three logins, the time, the browser and operating system, and:

- **Case 1:** a screenshot of the mail with its subject, sender and body, and the `mail_log` row.
- **Case 2 and baseline:** the `mail_log` query showing **no** new row after the login, and the
  `login_history` rows showing the login was recorded.

```
# users-service database (MySQL): what the user's history holds
docker exec -it mysql mysql -u root -p -e "SELECT logged_in_at, browser_family, os_family, country, city \
  FROM users.login_history WHERE user_id = '<user id>' ORDER BY logged_in_at DESC LIMIT 10;"

# notifications database (PostgreSQL): did the mail go out
docker exec -it notifications-db psql -U notifications -d notifications -c "SELECT created_at, sent_at, \
  status, failure_reason, last_error FROM mail_log WHERE recipient = '<address>' AND template_id = \
  'EMAIL_NEW_DEVICE_LOGIN' ORDER BY created_at DESC LIMIT 10;"

# logs of both services around the login
docker logs --since 10m users-service 2>&1 | grep -E "LOGIN_HISTORY|LOGIN_ALERT|GEO_"
docker logs --since 10m notifications-service 2>&1 | grep -E "EMAIL_NEW_DEVICE_LOGIN|Mail event"
```

## When it does not work

| Symptom | Likely cause | Where to look |
|---|---|---|
| No mail and no `mail_log` row | Flag off, image older than 2.1.0, or no client IP reached users-service | Preconditions 1 and 2; `LOGIN_HISTORY_NOT_RECORDED` in the users log |
| `mail_log` row `FAILED` with `UNKNOWN_TEMPLATE` | The notifications image has no template for this type | Precondition 3; the record is also in `mail.events.dlt` |
| `mail_log` row `FAILED` with `RECIPIENT_QUOTA` | More than 5 mails in 10 minutes to that address | Wait 10 minutes |
| `mail_log` row `SENT`, nothing in the inbox | Brevo delay or spam filter, or Mailpit not wired | The spam folder; precondition 4 |
| Case 2 sends a notice | The `User-Agent` family is not recognized (shows as `Other`), or the history was purged (retention is 30 days) | `login_history.browser_family` of the row |
| Case 1 sends nothing | Same browser and system family as an earlier login, or the account had no history in 30 days | Compare `browser_family` and `os_family` in `login_history` |
| The place never changes the result | No GeoIP database (the `prod` profile of users-service does not download it), or a private IP | `GEO_WAITING` or `GEO_DISABLED` in the users log |
