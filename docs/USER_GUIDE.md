# 3dotz Scanner – User Guide

3dotz Scanner turns your phone into a private document scanner. Everything stays on your phone: the app has no internet access, no account and no ads, and every page is stored encrypted.

**Contents**
1. [Install on Android](#1-install-on-android)
2. [Install on iPhone](#2-install-on-iphone)
3. [Using the app](#3-using-the-app)
4. [Your data and privacy](#4-your-data-and-privacy)
5. [Troubleshooting](#5-troubleshooting)

---

## 1. Install on Android

**Needs:** Android 8.0 or newer.

You receive a file such as `3dotz-Scanner-1.0.0.apk` (about 40 MB).

1. **Get the file onto the phone.** Any of these work: WhatsApp/Telegram (send as *document*, not as a photo), email attachment, Google Drive, or a USB cable (copy it to *Downloads*).
2. **Open it.** Tap the file in the chat, email or Files app (*Files → Downloads*).
3. **Allow the install.** The first time, Android says *"For your security, your phone is not allowed to install unknown apps from this source."* Tap **Settings**, turn on **Allow from this source**, then go back.
   (On Samsung: *Settings → Apps → ⋮ → Special access → Install unknown apps* → the app you opened the file from.)
4. Tap **Install**.
5. If **Google Play Protect** shows *"Unsafe app blocked"* or *"Send app for scanning?"*: tap **More details → Install anyway** (or **Don't send**). This appears because the app is a test build that isn't from the Play Store; the app has no internet permission at all.
6. Tap **Open**. You can switch *Install unknown apps* off again afterwards.

**Updating:** install the newer `.apk` the same way; your documents stay. If Android says *"App not installed as package conflicts with an existing package"*, the new file was signed differently. Make an encrypted backup first (see [Backup](#backup-and-moving-to-a-new-phone)), uninstall the old app, install the new one and restore.

---

## 2. Install on iPhone

**Needs:** iOS 15 or newer (QR code scanning needs iOS 16).

Apple only lets apps outside the App Store run if they are signed for *your* iPhone. There are three ways, depending on what you have:

| Way | You need | Lasts |
|---|---|---|
| A. Via the developer's Mac | Bring your iPhone and a cable to the developer | 7 days |
| B. Sideloadly (do it yourself) | A Mac or Windows PC, a free Apple ID, the `.ipa` file | 7 days, renew any time |
| C. TestFlight (later) | Only an email invitation | 90 days per build |

### A. Via the developer's Mac
1. Unlock the iPhone and connect it with a cable to the developer's Mac. Tap **Trust This Computer**.
2. Turn on **Developer Mode**: *Settings → Privacy & Security → Developer Mode* → on, restart, confirm.
3. The developer installs the app.
4. Do the [first-launch trust step](#first-launch-trust-the-developer).

### B. Sideloadly (do it yourself, Mac or Windows)
You receive `3dotz-Scanner-1.0.0-unsigned.ipa`. Sideloadly signs it with **your own free Apple ID** so it runs on your iPhone.

1. **Windows only:** install **iTunes** and **iCloud** from apple.com (not the Microsoft Store versions).
2. Download **Sideloadly** from **sideloadly.io** (the official site only) and install it.
3. Connect the iPhone with a cable, unlock it, tap **Trust This Computer**.
4. Open Sideloadly:
   - drag the `.ipa` file onto the IPA icon,
   - choose your iPhone under *iDevice*,
   - type your **Apple ID** email,
   - click **Start** and enter your Apple ID password when asked (and the two-factor code).
   Your Apple ID details go only to Apple, to create the signing certificate. A spare Apple ID works too, if you prefer.
5. Turn on **Developer Mode** (*Settings → Privacy & Security → Developer Mode*), restart, confirm.
6. Do the [first-launch trust step](#first-launch-trust-the-developer).

**Every 7 days** the app stops opening (*"3dotz Scanner is no longer available"*). Your documents are **not** lost: connect the phone and run Sideloadly again with the same `.ipa` and the same Apple ID. Sideloadly can also refresh automatically over Wi-Fi while it is running.
Don't delete the app to fix it: deleting the app deletes its documents.

Limits of a free Apple ID: at most 3 sideloaded apps per iPhone at a time.

### C. TestFlight (once the developer has a paid Apple account)
1. Install **TestFlight** from the App Store.
2. Open the invitation email or link and tap **Accept / Install**.
3. Updates appear in TestFlight. No cable, no Developer Mode, no trust step.

### First launch: trust the developer
The first time, tapping the app shows *"Untrusted Developer"*.
1. *Settings → General → VPN & Device Management*.
2. Under *Developer App*, tap the Apple ID shown (the developer's for way A, yours for way B).
3. Tap **Trust "Apple Development: …"** → **Trust**.
4. Open **3dotz Scanner**.

---

## 3. Using the app

### First start
- Allow **camera** access when asked (for scanning and QR codes). Nothing else is requested.
- On Android the first scan may take a moment while Google Play services prepares the scanner.

### Home screen
- **Scan** (big button, bottom right): opens the document camera. It finds the page edges automatically and takes several pages in a row. Tap the shutter, adjust the corners if needed, then **Save** / **Done**.
- **Photos** button (small, above Scan): turn existing photos into a document.
- **Import** button (small, top): import **PDF** files or images from Files, Drive, downloads, etc. Password-protected PDFs ask for their password.
- **Search** (🔍): searches titles **and the text inside pages** (recognised automatically after scanning).
- **QR code** button: scan QR codes and barcodes. Links open in the browser, Wi-Fi codes show the password to copy, contacts/phone numbers/emails/locations get the matching action.
- **Sort**: last modified, date created, or name.
- **Tags**: chips under the search bar filter documents by tag.
- **Long-press** a document to select several: then **Merge into one document** or **Delete**.
- **⋮ menu → Recently deleted / Settings.**

**Opening files from other apps:** in WhatsApp, Mail, Files, etc., use *Share / Open in* → **3dotz Scanner** for PDFs and images.

### Inside a document
- **⋮ menu → Rename**, **Edit tags**, **Duplicate**, **Reorder pages** (drag), **Merge another document**, **Compress**, **Delete**.
- **Add pages**: scan more, or add from photos or files.
- **Long-press** pages to select them: **Delete pages** or **Move to new document**.
- **Copy all text**: the recognised text of all pages.
- **Share** button:
  - **PDF**: page size (A4, Letter, Legal, A5, Fit to page), quality (High / Balanced / Small), **ID card layout** (front and back of a card on one sheet at real size), **page numbers**, a **watermark** (e.g. *"Copy for bank use only"*), and **password protection** (AES-256). The PDF is searchable: you can select and search its text in any PDF reader.
  - **Images (JPG)**, **Long image (JPG)** (all pages in one tall picture, handy for WhatsApp), **Text (TXT)**.
  - **Print**: to AirPrint, Mopria or any installed printer.

### Editing a page
Tap a page to view it, then:
- **Edit page**:
  - **Crop** – drag the corners; **rotate**.
  - **Filter** – *Original*, *Magic colour* (bright, clean colours), *No shadow* (removes hand and phone shadows), *Greyscale*, *B&W*.
  - **Adjust** – brightness and contrast.
  - **Redact** – draw black boxes over private details (they are burnt into the image, not just covered).
  - **Undo** / **Reset** while editing.
- **Annotate and sign**: pen, highlighter, text notes, eraser, and **signature** (draw it once; it is saved encrypted for next time).
- **Recognised text**: view and copy the page's text, **Correct text** to fix mistakes, or **Recognise again**.
- **Share page as image**, **Delete page**.

### Compress
*Document → ⋮ → Compress*: **Medium** (sharp on screen and for most printing) or **Strong** (smallest; for reading and email). Recognised text and annotations are kept. This replaces the stored pages, so it can't be undone.

### Text recognition languages
*Settings → Text recognition language*. Every choice also reads English/Latin script.
- **iPhone:** Automatic (covers Latin, Cyrillic, Arabic, Thai, Vietnamese…), Chinese, Japanese, Korean.
- **Android:** Automatic, Latin, Chinese, Devanagari (Hindi, Marathi, Nepali…), Japanese, Korean. Non-Latin languages are downloaded once by Google Play services when you pick them.
After changing it, the app offers to read existing pages again.

### Recently deleted
Deleted documents stay here for **30 days** (still encrypted). **Restore** them, or **Erase now** / **Empty**.

### Settings
- **App lock**: require Face ID, fingerprint or the phone passcode; **Lock after** leaving the app (immediately, after 30 seconds, 1 minute or 5 minutes).
- **Delete saved signature**.
- **Create encrypted backup** / **Restore from backup** (see below).
- **Erase all data**: hold the button to destroy the encryption key and every document. Cannot be undone.
- **Share error report**: if something went wrong, send this to the developer (WhatsApp, email…). It lists the errors the app recorded, the app version and the phone model, and contains **no document content, file names or passwords**. **Clear error log** empties it.
- **Open-source licences**.

### Backup and moving to a new phone
Documents are encrypted with a key that lives **only on this phone**. They are not in iCloud/Google backups, and uninstalling the app deletes them. To keep them:
1. *Settings → Create encrypted backup*, choose a password, save the file (Files, Drive, a computer…).
2. On the new phone or after reinstalling: *Settings → Restore from backup*, pick the file, enter the password.
**Without the password the backup cannot be opened by anyone, including the developer.**

---

## 4. Your data and privacy
- No internet access (on Android the app doesn't even have the permission), no account, no analytics, no ads.
- Pages, text, annotations and signatures are encrypted with AES-256 on the phone.
- Text recognition and QR scanning run on the phone (Apple Vision; Google ML Kit on Android).
- Files leave the app only when **you** share, print or export them.

---

## 5. Troubleshooting

| Problem | Fix |
|---|---|
| Android: *"App not installed"* | Not enough space, or an older copy signed differently is installed: back up, uninstall, reinstall, restore. |
| Android: file opens as text / won't open | It was renamed or sent as a photo. Send it again as a *document*, ending in `.apk`. |
| Android: Play Protect warning | *More details → Install anyway*. |
| iPhone: *"Untrusted Developer"* | [Trust the developer](#first-launch-trust-the-developer). |
| iPhone: *"no longer available"* after a week | Re-install with the same method (A or B). Documents stay. |
| iPhone: Sideloadly *"Developer Mode"* error | *Settings → Privacy & Security → Developer Mode* → on → restart. |
| iPhone: Sideloadly *"maximum number of apps"* | Free Apple IDs allow 3 sideloaded apps; remove one (or wait a week). |
| Android: Scan opens the phone's plain camera app instead of Google's scanner | Google Play services is out of date. Play Store → search *Google Play services* → **Update** (or Settings → Apps → Google Play services → App details). Scanning still works meanwhile. |
| Android: *"Camera access is needed to scan"* | Settings → Apps → 3dotz Scanner → Permissions → Camera → *Allow only while using the app*. |
| QR button missing on iPhone | QR scanning needs iOS 16 or newer. |
| Camera doesn't open | Allow camera: *Settings → 3dotz Scanner → Camera* (iPhone) / *Settings → Apps → 3dotz Scanner → Permissions* (Android). |
| Text not found in search | Check *Settings → Text recognition language* matches the document, then *Recognise again* on the page. |
| App shows *"3dotz Scanner could not start"* | Tap **Share error report** and send it to the developer, then **Try again**. Your documents are not changed. |
| Something else goes wrong | *Settings → Share error report* and send it to the developer, with a few words on what you were doing. |
| Forgot the backup password | It can't be recovered. Make a new backup from the phone that still has the documents. |
