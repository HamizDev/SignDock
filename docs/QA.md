# Manual acceptance · 0.0.1

Use a dedicated least-privilege team API key, an existing registered test device, and a disposable Bundle ID under your control.

| Test | Expected |
|---|---|
| Open without credentials | No network or resource mutation |
| Bad P8, invalid issuer | Rejected; no credential saved |
| Incorrect P12 password | Error; no private material retained |
| P12 from another team | No exact match, cannot apply |
| Expired certificate | No exact match |
| Valid team credentials | Certificates/devices fetched via official API |
| Disabled device | Not available in picker |
| Preview new ID | Read-only; no resource created |
| Cancel confirmation | No writes |
| Existing active matching profile | Reuse, no creation |
| Existing profile wrong certificate/device/expired | New profile preview, confirmation required |
| Successful creation | Export original profile only after certificate, device, type, team hint and expiry checks |
| API 401/403/429 | Error surfaced, no automatic retry |
| After uncertain write failure | Re-preview before retry |
| Remove local credentials or cache | No remote revoke/delete |
| Relaunch | Device-only keychain restores credentials/public cert/last profile |
| Inspect app network | Only api.appstoreconnect.apple.com for API calls |
| Exported profile | Verify using Apple signing tooling before installation |

No real-account request or device build has been executed as of the initial commit. Test locally with your own credentials. Never paste keys into issue reports. Profile XML is a metadata parser, not independent CMS signature verification.
