# MFA and Password Reset — Rollout Plan (MFAnPassword)

This document explains the rollout plan for Multi-Factor Authentication (MFA) and password reset practices, what to do to start in the live environment, deadlines by admin/account type, and step-by-step procedures for MFA enrollment and password resets.

> **Assumptions (edit these to match your org):**
> - “Live” means the production/production-adjacent system(s) managed by your organization (e.g. IdP/SSO, cloud console, internal admin portals).
> - Dates below are examples; replace with your real calendar dates and communicate them in your change channels.
> - Account types referenced: **Super Admin**, **Org/Tenant Admin**, **Service/Break-glass Admin**, **Standard Admin** (privileged operational role), **Helpdesk/Support Admin** (reset-capable but limited scope).

---

## 1) Rollout plan (overview)

### Goals
- Require MFA for all admin and privileged accounts in live systems.
- Standardize password reset flow (self-service where safe, verified assisted reset elsewhere).
- Reduce risk from shared/weak credentials and credential stuffing.

### Phases
1. **Preparation (T-14 days to T-7 days)**
   - Confirm IdP/MFA provider capabilities (TOTP app, hardware key, SMS only as fallback if unavoidable).
   - Inventory all admin accounts by type and owner.
   - Publish this plan and deadlines; open a support channel for questions.
2. **Pilot (T-7 days to T-3 days)**
   - Enroll a small group (e.g. 1–2 Super Admins, 1 Org Admin) to validate steps and messaging.
   - Fix gaps in instructions, helpdesk runbooks, and recovery codes handling.
3. **Live start / enforcement ramp (T-0)**
   - Enable MFA requirement for targeted groups per schedule below (soft enforcement first if available: “warn then block”).
   - Helpdesk ready for verified resets and MFA recovery.
4. **Hard enforcement (T+7 days after live start, unless stated otherwise)**
   - Block admin sign-in without compliant MFA for in-scope accounts.
   - Review exceptions list (must be time-bound and approved).
5. **Post-rollout (T+14 days)**
   - Audit: % enrolled, failed logins due to MFA, reset ticket volume.
   - Remove temporary exceptions or renew with written approval.

---

## 2) What I need to do in the live environment to get it started (operator / rollout owner checklist)

Complete these before announcing “live start” (T-0):

1. **Access and safety**
   - Use a **named Super Admin** account (not shared). Confirm you have **break-glass** access documented offline (sealed instructions) in case MFA locks you out during setup.
   - Verify you can reach the IdP/admin console from a trusted network/device.

2. **Inventory (export/list)**
   - List every admin account: email/UPN, account type, owner, last login, MFA status (if visible), recovery email/phone on file.
   - Flag accounts with no owner or shared mailboxes — assign an owner or plan decommissioning before enforcement.

3. **Choose MFA policy (live)**
   - Prefer **phishing-resistant** where possible (hardware security key / passkey) for Super Admin and Service/Break-glass Admin.
   - Minimum baseline: **authenticator app (TOTP)** or platform authenticator; avoid SMS as the only factor for high-privilege roles if policy allows.
   - Define allowed methods and whether “remember device” is allowed (limit duration, e.g. 7–14 days max for admins).

4. **Configure the system (live)**
   - In IdP/tenant security settings: create/enable MFA requirement policy scoped to admin groups/roles first (pilot), then expand to all admin types per schedule.
   - If available, enable **grace period** messaging and **self-service enrollment** before hard block.
   - Configure **password policy** alignment (length, breach check if available) and ensure reset links/tokens expire (e.g. 15–60 minutes).

5. **Prepare recovery**
   - Ensure admins can generate/store **recovery codes** at enrollment (and you document where they are stored safely).
   - Define break-glass procedure: how many approvers, where sealed credentials live, how usage is logged.

6. **Comms and tickets**
   - Send announcement with: go-live date, who is affected, deadlines by role (see §3), links to this doc, helpdesk contact, and “do not share codes” warning.
   - Create/label tickets queue (e.g. `MFA-ROLL` / `PWD-RESET-ADMIN`) and staff helpdesk for peak days.

7. **Execute live start (T-0)**
   - Turn on enforcement for **Pilot** group → verify sign-in + enrollment flow end-to-end.
   - Turn on for next groups per schedule (or all at once only if you explicitly chose that). Log changes (who/when/what scope).

8. **Verify**
   - Sample test: new admin sign-in requires MFA; password reset requires identity verification steps as defined.
   - Monitor auth logs for spikes in failures; be ready to pause enforcement scope if there is a systemic issue (document the decision).

---

## 3) What each admin needs to do, by what date (to be safe)

Use these **example deadlines** — replace with your actual dates (e.g. `2026-04-01`). “By 23:59 local time on <date>” unless stated.

| Account type | Who is included (examples) | What they must do | Deadline (example) | If not done by deadline |
|---|---|---|---|---|
| **Super Admin** | Global/root admins, tenant owners | Enroll approved MFA (hardware key preferred + backup TOTP). Store recovery codes offline. Confirm break-glass contact knows procedure. | **T-5 days** (before broad enforcement) | Risk of lockout at hard enforcement; may require emergency break-glass process (slower, audited). |
| **Org/Tenant Admin** | Workspace/org admins, billing/security admins | Enroll MFA (TOTP or platform authenticator minimum). Verify recovery email/phone. Complete a test sign-in on a second device/browser. | **T-2 days** | Sign-in blocked when enforcement hits their group (if hard enforcement on that date). |
| **Service/Break-glass Admin** | Automation admins, emergency accounts | Enroll phishing-resistant MFA where supported; otherwise strongest available. Document custody of secrets/recovery codes in vault. Rotate passwords per policy after enrollment if required. | **T-5 days** | Treated as high risk; access may be disabled until compliant (per security policy). |
| **Standard Admin** (privileged ops) | Role-based admins (e.g. user admin, app admin) | Enroll MFA using approved method. Remove shared accounts; use named accounts only. | **T-0 (live start day)** or per wave | Blocked from admin actions/sign-in when enforcement applies to their group. |
| **Helpdesk/Support Admin** (reset-capable) | Staff who can reset passwords/unlock accounts | Enroll MFA. Complete internal training on verified reset steps (§5). Know when to escalate to Super Admin/Security. | **T-7 days** | Cannot perform resets in enforced flows until compliant; queue backlogs risk. |

**Everyone (all admin account types):**
- **By enrollment day:** use a **personal** authenticator/device where policy allows; never share OTP codes or recovery codes.
- **Within 24 hours after enrollment:** save recovery codes in an approved secure location (password manager entry marked “MFA recovery”, or sealed envelope for break-glass only as defined).
- **Ongoing:** if you lose your MFA device, follow **§5 Password reset / MFA recovery** (do not improvise by sharing accounts).

---

## 4) MFA process — step by step (all admins/account types)

### 4.1 Before you start
- Have ready: your admin username/email, access to a smartphone/computer for authenticator, and (if required) a hardware security key.
- Use a **private, trusted device** and network. Close shared screens.
- Confirm you know the **official** sign-in URL (bookmark it) to avoid phishing.

### 4.2 Enrollment (self-service, typical)
1. Sign in to the admin portal/IdP with your current username and password.
2. When prompted **“Set up multi-factor authentication”** (or go to **Security / Account security / MFA** in settings), choose an allowed method:
   - **Authenticator app (TOTP):** install an approved app (e.g. Google Authenticator, Authy, 1Password, Microsoft Authenticator) if you don’t have one.
   - **Passkey / platform authenticator:** follow browser/OS prompts (Touch ID, Face ID, Windows Hello).
   - **Hardware security key (FIDO2):** insert/tap key when prompted; register a backup key if offered and policy requires.
3. For TOTP: scan the QR code (or enter the setup key manually if QR fails). Enter the **6-digit code** shown in the app to confirm.
4. **Save recovery codes** immediately:
   - Download or copy the codes shown.
   - Store them in an approved location (see §3). Treat like passwords.
   - If the system allows, confirm you’ve saved them (checkbox) before finishing.
5. (If offered) Add a **backup method** (second TOTP device registration flow, second security key) — recommended for Super Admin and Org Admin.
6. Sign out and sign back in to **verify** MFA is required and works.

### 4.3 Day-to-day sign-in with MFA
1. Enter username/email and password.
2. When prompted, provide MFA:
   - TOTP: open authenticator app → enter current code.
   - Passkey/key: approve biometric/tap key as instructed.
3. Only approve prompts you initiated. Deny and report unexpected prompts.

### 4.4 If you lose your MFA device (no access to codes)
- **Do not** create a shadow account. Use the official recovery path:
  - Try **backup method** if you enrolled one.
  - If none: start **assisted recovery** via Helpdesk/Security (§5) with identity verification. This may take longer and is logged.
- For **Super Admin / Service Admin** lockouts, follow the **break-glass** runbook defined by Security (separate sealed document) — only authorized people may execute it.

### 4.5 Re-enrollment (new phone, replaced key)
1. Sign in using an existing valid MFA method (or recovery flow if policy allows self-service re-enroll).
2. Go to Security settings → remove the old method **only after** adding the new method and verifying it works.
3. Regenerate recovery codes if the system invalidates them; store new codes securely.

---

## 5) Password reset process — step by step (all admins/account types)

### 5.1 Principles
- **Never** send passwords over chat/email in plain text. Use official reset links or temporary credentials delivered through approved channels only.
- Verify identity before resetting accounts with admin privileges (stronger checks for Super/Org/Service Admin).
- Log all assisted resets (ticket ID, who requested, who performed, time, reason).

### 5.2 Self-service password reset (if enabled)
1. Go to the official sign-in page → **“Forgot password?”** (or equivalent).
2. Enter your admin email/UPN.
3. Complete verification step shown (often email link, sometimes MFA challenge if already enrolled).
4. Follow the link **within the expiration window** (e.g. 15–60 minutes). Do not forward the link.
5. Set a new password that meets policy (length, complexity, not breached/reused per policy). Use a password manager.
6. If MFA is already enabled, sign in with new password + MFA and confirm access.
7. If you suspect compromise, also review active sessions and notify Security/Helpdesk.

### 5.3 Assisted password reset by Helpdesk/Support Admin (verified)
**Use when:** user locked out, no self-service email access, or policy requires assisted reset.

**Identity verification (minimum — adjust to your policy):**
- **Standard Admin:** verify via pre-registered work email + at least one of: manager confirmation in ticket, known device/IP context, or answers to non-public verification questions recorded in HR/IT system.
- **Org/Tenant Admin:** same as Standard **plus** verbal/video callback to a number on file or approval from another Org Admin/Super Admin in ticket.
- **Super Admin / Service/Break-glass Admin:** require **two-person approval** (e.g. Security + another Super Admin) and documented ticket; perform reset only through approved break-glass/admin tools. Prefer rotating secrets via vault procedures over “temporary password” when applicable.

**Steps:**
1. Open/attach ticket with requester identity details and reason.
2. Perform verification above; record outcome in ticket (do **not** record secrets).
3. Trigger reset via official admin console:
   - Send **reset link** to verified email, OR
   - Set **temporary password** that must be changed at next sign-in (preferred over long-lived temp passwords).
4. If MFA is lost/broken, handle under **MFA recovery** path (may be combined): reset password alone is not sufficient to bypass MFA except through defined recovery workflows.
5. Communicate temporary credentials only through approved secure channel; instruct user to change immediately and re-enroll MFA if required.
6. Close ticket with summary (no sensitive data).

### 5.4 After any password reset (all types)
- Sign in, set a strong unique password, re-confirm MFA works.
- Review recent account activity/sessions; sign out unknown sessions.
- Report anything suspicious (unexpected resets, unknown MFA enrollments) to Security immediately.

---

## 6) Support and escalation
- **Helpdesk:** first line for enrollment help, verified self-service failures, standard resets.
- **Security / Platform Admin:** MFA policy changes, suspected compromise, Super/Service Admin lockouts, break-glass execution.
- **Emergency:** if you suspect active account takeover, disable sessions per runbook and escalate immediately (do not wait for “deadline”).

---

## 7) Quick checklist (printable)

**Rollout owner (me):** inventory done → policy set → pilot verified → comms sent → enforcement turned on by waves → audit after 14 days.

**Every admin:** enroll MFA by deadline → save recovery codes securely → test sign-in → use official reset flow only → never share codes/passwords.