# FairLedger BYO-GCP Firestore Setup & Security Rules (`ADR-008`, `FEAT-P3-04`)

Most users should keep **Default: Your Google Drive (Zero Setup)** (`drive.file`).  
This guide is only for power users or family/group admins who want to connect their **own** Google Cloud / Firebase Firestore project (`Advanced: Your Own GCP / Firestore Project`).

---

## 1. Create & Enable Your Firebase / GCP Project

1. Open [Firebase Console](https://console.firebase.google.com/) and create a project (e.g., `family-fairledger-sync`).
2. Under **Build -> Firestore Database**, create a database (default database ID: `(default)`).
3. Under **Build -> Authentication -> Sign-in method**, enable **Google** authentication.
4. Collect your config values from **Project Settings -> General**:
   - **Project ID** (e.g., `family-fairledger-sync`)
   - **Web API Key** (`apiKey` / `current_key` in `google-services.json`)
   - **Database ID** (usually `(default)`)
   - *(Optional)* **App ID** (`appId` / `mobilesdk_app_id`)

*(Tip: In FairLedger -> Settings -> Cloud Sync Backend -> BYO-GCP, you can paste `google-services.json` directly or enter fields manually.)*

---

## 2. Copy-Pasteable `firestore.rules`

Deploy the rules below under **Firestore Database -> Rules** so only authenticated group members (verified by Firebase ID token email) can read or write a group's documents, encrypted member op logs, and receipts:

```javascript
rules_version = '2';
service cloud.firestore {
  match /databases/{database}/documents {
    function isSignedIn() {
      return request.auth != null && request.auth.token.email != null;
    }

    function normalizedEmail() {
      return request.auth.token.email.lower();
    }

    function isGroupMember(groupId) {
      return isSignedIn() &&
        exists(/databases/$(database)/documents/groups/$(groupId)) &&
        normalizedEmail() in get(/databases/$(database)/documents/groups/$(groupId)).data.memberIds;
    }

    match /groups/{groupId} {
      // Allow creating a group only when caller includes themselves in memberIds.
      allow create: if isSignedIn() &&
        normalizedEmail() in request.resource.data.memberIds;

      // Allow reads and updates only to existing group members.
      allow read, update: if isSignedIn() &&
        normalizedEmail() in resource.data.memberIds;

      allow delete: if false;

      // Per-member op logs (plaintext JSON or AES-256-GCM EncryptedSyncRepository blobs).
      match /memberLogs/{fileId} {
        allow read, write: if isGroupMember(groupId);
      }

      // Optional individual operation documents.
      match /ops/{opId} {
        allow read, write: if isGroupMember(groupId);
      }
    }

    // Encrypted or compressed receipt blobs stored in Firestore (keyed as "<groupId>__<receiptId>").
    match /receipts/{receiptDocId} {
      allow read, write: if isSignedIn() &&
        resource != null &&
        resource.data.groupId != null &&
        isGroupMember(resource.data.groupId);

      allow create: if isSignedIn() &&
        request.resource.data.groupId != null &&
        isGroupMember(request.resource.data.groupId);
    }
  }
}
```

---

## 3. End-to-End Encryption (E2EE) Compatibility

When E2EE is enabled for a group (`FEAT-P3-03`), FairLedger's `EncryptedSyncRepository` wraps `GcpFirestoreSyncRepository` and encrypts every `memberLogs/{fileId}` and `receipts/{docId}` payload with **AES-256-GCM** before upload. Even the owner of the GCP project cannot read encrypted group expenses in Firebase Console without the QR/key secret.
