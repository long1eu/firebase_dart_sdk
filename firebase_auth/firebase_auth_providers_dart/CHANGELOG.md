## Unreleased

- Fixed: an error of an email and password request sent with a reCAPTCHA Enterprise token (a sign-in, a sign-up,
  an email action under a protected provider) lost its `serverResponse`, and every run of seven digits or more
  in its message was replaced by `<redacted>`, as for a phone request. Only the token is removed now: from the
  message and the server code, and a `serverResponse` that repeats the token is dropped whole. An error that does
  not hold the token is thrown as the backend gave it.
- Fixed: a phone sign-in (`signInWithCredential` and the other calls that take a phone credential) and an SMS
  second factor (`resolveSignInWithPhone`) whose session the storage refused to write threw a plain
  `FirebaseAuthException` with the code `session-not-saved`. They now throw the
  `FirebaseAuthSessionNotSavedException` every other sign-in throws, so `on FirebaseAuthSessionNotSavedException`
  matches and `user` and `storageError` are there. Exceptions of any other subclass thrown during a phone request
  (one a callback of yours throws) are still rebuilt as a plain `FirebaseAuthException` without the phone number.
- Security: `OAuthTokenProvider.serviceAccount(tokenUri:)` accepts only an `https` URL, or an `http` URL of a
  loopback host (`localhost`, `127.0.0.1`, `[::1]`), and throws an `ArgumentError` for anything else, without
  repeating the URL. The signed assertion is sent to that URL and its audience is always Google's token endpoint,
  so an `http` URL showed it to the network and whoever read it could exchange it for an access token of the
  service account. A test that passed an `http` URL of another host must use `https` or a loopback address.
- `OAuthTokenProvider.serviceAccount`: an `expires_in` that is not finite (`1e999`), not positive or longer than 24
  hours gives a token of one hour, as a missing one does. A non-finite one failed the token request with an
  `UnsupportedError`.
- Security: `FileAuthStorage` deletes the staging directories that a killed process left next to the session file.
  A process killed during a write left `.<name>.<pid>_<random>.d/<name>` with the session in it (owner-only, like
  the file), and nothing removed it, not even a sign-out. Every write and sign-out now deletes those of its own
  file that are older than one hour. Only real directories with exactly that name are deleted, never a link and
  never the directories of another file; a failure is ignored and tried again at the next write.
- Documentation of `FileAuthStorage`, no change of behaviour:
  - Two processes that share one file are not ordered, and a write by one can bring back a session the other has
    just signed out. Use one file per program.
  - The path should not be a symbolic link: a write replaces the link, a sign-out removes it, and the target keeps
    the session it held.
  - Only the directory of the file gets mode 0700 when this class creates it. The parents created on the way get
    the default mode of the process; the documentation said they got 0700 too.
- Fixed: with `BestWebAuthStorage`, a `signOut()` made while IndexedDB did not answer was lost when the app then
  cleared `localStorage` (the marker that recorded it went too): the session stayed in IndexedDB and the next load
  restored the user. The page now remembers which session the sign-out ended, deletes it once IndexedDB answers,
  and reads "signed out" until then. A session written after the sign-out, by this tab or another, is left alone.
  Not covered: a page that closes right after `localStorage.clear()`, or that had never read the session from
  IndexedDB. Clear `localStorage` before `signOut()`, not after.

## 0.8.0

- Security: on the web, an update of the signed-in user's session (a rotated refresh token, changed
  user data) is stored only over a stored session of the same user, and the look and the write are
  one step of the storage: one `readwrite` transaction in IndexedDB. Before, they were two
  transactions, a look that failed let the write go on, and a retry after a failed update did not
  look at all, so a tab could store a session again after another tab had signed out. When the
  storage holds nothing or another user, the tab takes that state over, as before.
  - Breaking: `ObservableAuthStorage` has a new method, `writeIf(key, value, replaces)`. A storage of
    your own that implements the interface must add it.
  - Breaking: an update is no longer written over a value that is not a session of this backend.
  - Not changed: a sign-in whose first write failed (`session-not-saved`) is still stored by the
    next token change without a look at the storage.
  - Known limits: in `localStorage` the look and the write are one step within a tab's process, not
    across processes; and while another tab holds the IndexedDB store, an update fails
    (`getAccessToken` throws the error of the storage, with the new token in use) for as long as
    that lasts. There is no bound; the JS SDK is the same.
- Security: `BestWebAuthStorage` no longer leaves IndexedDB because it was slow or failing at start.
  Before, a probe that took longer than 2.5 s, or failed for any reason, chose `localStorage` for the
  life of the page: the app started signed out, `signOut()` deleted nothing, and the session came
  back at the next load. Now `localStorage` is chosen only when the browser has no IndexedDB or
  refuses it (`SecurityError`, or `InvalidStateError` when it is opened).
  - A sign-in or sign-out made while IndexedDB does not answer is kept in `localStorage` under a
    marker, read from there by every tab and at the next load, and moved to IndexedDB later. `kind`
    stays `indexedDb`. `signOut()` no longer throws in that case, unless `localStorage` cannot take
    the marker either. With a plain
    `IndexedDbAuthStorage` a sign-in while IndexedDB is busy still throws `session-not-saved`.
  - Breaking: `restore()` now throws the error of the read where it used to start signed out
    without a word. `FirebaseAuth.forApp` installs the instance and rethrows, so catch the error
    there if the app should start signed out.
  - Start-up can take about 5 s before the first auth state while IndexedDB is busy (the probe,
    then the read, 2.5 s each).
  - `IndexedDbAuthStorage.isAvailable()` is unchanged.
- Security: in `BestWebAuthStorage`, a sign-out made in a tab without IndexedDB is no longer
  written over by a write that another tab had under way, and a sign-out is recorded in
  `localStorage` before the delete in IndexedDB, so a page that closes in between does not bring
  the session back. The marker key's value is now a token, not `1`.
- `IndexedDbAuthStorage` follows other tabs through a `BroadcastChannel`
  (`firebase_auth_providers_dart:<databaseName>`; a message names the key, never the value) and reads
  once when the tab becomes visible, gets the focus or comes back from the back/forward cache. It no
  longer reads IndexedDB every 800 ms in every tab. A read that fails is tried again after 250 ms,
  then less often, up to every 30 s. `pollInterval` is used only where `BroadcastChannel` is
  missing; `pollCount` and `isPolling` are about that fallback.
- Security: `setStorage` and `setPersistence` with nobody signed in no longer write to the storage they move to.
  0.7.0 emptied it first, also of the session of another backend (an instance of an Auth emulator pointed at the
  session file of the real service deleted the session in it) and of a value this package did not write. What
  that storage holds stays, and is not loaded (only `restore()` loads).
- `setStorage` and `setPersistence` with nobody signed in, on an instance that never read the storage it leaves
  nor wrote to it (made with the constructor, no `restore()` before the move; or moved there with nobody signed
  in): the move looks at that storage and deletes a session of the instance's own backend, so that the session an
  earlier run left does not stay. 0.7.0 left it. The session of another backend and a value this package did not
  write stay; a storage that cannot be read then is emptied (if in doubt, delete), as after a restore that could
  not read it. After a `restore()` that read the storage, the move leaves it as it is, as in 0.7.0.
- `setStorage` and `setPersistence` with nobody signed in no longer wait for the read of a change another tab
  made to the storage they leave (`ObservableAuthStorage`). While that read is under way the instance does not
  know what the storage holds, and the move empties it whatever it holds (if in doubt, delete): also the session
  of another backend, and a session of the instance's own backend that another tab has just stored, which is
  then not taken over (this tab stays signed out). It is the rule 0.7.0 has for a move that overtakes such a
  read, with a wider window: in 0.7.0 the write to the new storage gave the read time, so only a read slower
  than that write was overtaken. No token is sent anywhere.
- `useAuthEmulator` before the instance is used, with the host it already has and other `options`, is another
  configuration: a restored user is dropped and comes back.

## 0.7.0

- Security: a change of the signed-in user is announced in the step in which it happens. Before, `currentUser`,
  `uid` and `getAccessToken()` answered for a new user (or for nobody) while the events of the change were still
  waiting for the storage: for the write of the session after a sign-in, for the delete after a sign-out. In that
  window Firestore still queued and sent writes for the previous user, and Realtime Database kept the previous
  user's credential on its connection; a sign-in that a later sign-in or sign-out overtook during its write was
  never announced at all.
  - The events (`userChanges`, `onTokenChanged`, `idTokenChanges`, `authStateChanges`, in that order) are handed
    to the listeners before the instance enters the storage and before the call that caused the change completes.
    Code that is not a listener of the instance never reads a user from `currentUser` or `uid` whose event has
    not been delivered.
  - A sign-in is therefore visible before its future completes, and also when the future then throws (`cancelled`
    for one that a later call overtook; its sign-out or the next user follows as an event).
  - A sign-out is announced before the stored session is deleted. `await signOut()` before telling the user it is
    done: the sign-out is not in force when the call is made (it waits for a restore in progress and for the
    `beforeAuthStateChanged` callbacks), and the future completes when the delete is done.
  - `restore()` emits on `onTokenChanged` too (then `idTokenChanges` and `authStateChanges`, as before), so that a
    Realtime Database connection takes the restored user at once. So does a session another tab stored.
  - `FirebaseAuth.tokenChangedPlaceholder` (`'firebase-auth:token-changed'`) is the token of an `onTokenChanged`
    event for a signed-in user whose ID token is not there yet (a restored session, a session another tab stored,
    `updateCurrentUser` with such a user). It is no credential: a listener asks `getAccessToken()` for the token.
    The empty token is the event of a sign-out and of nothing else. Before, a session another tab stored was
    announced with the empty token.
  - Breaking: when the storage fails to write the session of a sign-in or of `updateCurrentUser`, the call throws
    a `FirebaseAuthSessionNotSavedException` (code `session-not-saved`, with `user` and `storageError`; before,
    the error of the storage). The user is signed in for this run and announced; the listeners get a turn of the
    event loop before the call throws. An older session in the storage (of another user, or unknown) is deleted
    in the same turn, so that the next start and other tabs do not bring the previous user back; other tabs that
    follow the storage sign out. When the storage refuses that delete too, it is owed like the delete of a failed
    `signOut`, and until it is paid or the session is written the previous user's session stays stored and comes
    back at the next start. The session is written at the next new token, which settles the owed delete.
  - A listener may call back into the instance from inside an event (`dispose`, `useAuthEmulator`, `signOut`,
    `updateCurrentUser`, `getAccessToken`): the events of what it causes are queued behind the event being
    delivered, every listener gets every event in the same order, and the storage is entered after the delivery.
    Before, `dispose()` or `useAuthEmulator()` from a listener of `onTokenChanged` threw a `StateError` inside the
    stream. A listener that changes the session on every event loops.
- Security: a session is bound to the backend that issued it (the real service, or one Auth emulator origin), so
  that a refresh token is only ever sent there. Before, an instance with an `emulatorHost` restored a session of
  the real service that was in its storage and sent its refresh token to the emulator host at the first refresh
  (over plain HTTP by default, and the host may be off the loopback interface); the emulator refused it and the
  stored session was deleted. `useAuthEmulator` after a restore did the same.
  - The stored session has a `backend` (stored format version 3): `production`, or the origin of the emulator. A
    session stored before (version 1 or 2) is one of the real service. A stored session of another backend is not
    loaded and not deleted: the instance starts signed out and makes no request, and the value stays until a
    sign-in on that instance writes over it (or deletes it, when its own write fails). The same holds for a session another tab stores
    (`ObservableAuthStorage`). A version 3 value without a valid `backend`, and a value of a version this
    package does not know, is treated like a value it did not write (before, a newer version was read for the
    fields this one knows). Older releases that read a version 3 value ignore `backend`.
  - "Not deleted" has two exceptions, both on purpose (if in doubt, delete): `AuthPersistence.none`, in the
    constructor and in `setPersistence`, empties the local storage whatever it holds; and after a restore whose
    read failed, `signOut`, `setStorage` and `setPersistence` empty the storage that could not be read (a move
    that overtakes the read of a change another tab made there does the same).
  - `setStorage` and `setPersistence` with nobody signed in no longer delete from the storage they leave (unless
    it is one of the two cases above, or the instance owes a delete there or may have left a session there):
    there is nothing to move, and what that storage holds, the session of another backend or a value this
    package did not write, stays. Before, the last step of the move deleted it.
  - A listener of `authStateChanges()` or `idTokenChanges()` that comes while a restore reads, before a
    `useAuthEmulator`, gets the user of the emulator as its first event, not `null` first.
  - Breaking: `useAuthEmulator` throws a `FirebaseAuthException` with the code `emulator-config-failed` once the
    instance was used: after a request was started, after `signOut`, `updateCurrentUser`, `setStorage` or
    `setPersistence`, and on every instance of `forApp` (pass `emulatorHost` to `forApp`). The configuration the
    instance already has is a no-op. This is stricter than `connectAuthEmulator` of the JS SDK, where only a
    request counts. On a disposed instance it throws `FirebaseAuthDisposedError`.
  - Before the instance is used, `useAuthEmulator` leaves it as a new instance constructed with that
    `emulatorHost` would be: a session it had restored is dropped from memory (the storage is not touched), and
    when `restore()` was called the storage is read again; `authStateReady()` completes when that has finished.
  - `updateCurrentUser` throws `invalid-user-token` for a user of an instance of another backend.
  - The emulator and the real service share the one stored value of a storage key: a sign-in on one writes over
    the stored session of the other. `127.0.0.1:9099` and `localhost:9099` are two backends.
- Breaking: `forApp` throws a `FirebaseAuthException` with the code `already-initialized` while the app has a live
  (not disposed) instance of `forApp`, whatever the arguments (the JS SDK returns the first instance when the options
  are equal). Before, a second call made another instance on the same storage key and replaced the first as the token
  provider of the app, which kept its session and its refresh timer. The instance is reserved before the first
  `await`, so of two calls that run at the same time only the first succeeds. After a `forApp` whose restore threw,
  call `restore()` on the installed instance (`app.authProvider`); to create another, `dispose()` the first.

## 0.6.0

- Renamed `AuthUser` to `User`, `GetTokenResult` to `IdTokenResult`, `useEmulator` to `useAuthEmulator` and `revokeToken`
  to `revokeTokenWithAuthorizationCode`, and added `getIdToken([forceRefresh])` and
  `getIdTokenResult([forceRefresh])` for the signed-in user (matching FlutterFire).
- Renamed `FirebaseUserAuth` to `FirebaseAuth` (matching FlutterFire).
- Renamed `FirebaseUserAuthDisposedError` to `FirebaseAuthDisposedError`.
- Requires firebase_app_dart ^0.3.0.

## 0.5.4

- Security: more cases in which a storage kept a session that should have been deleted, or lost the session of
  another user:
  - `setPersistence` or `setStorage` whose write the new storage refused: the write can land all the same, and a
    sign-in during the move can leave the session of the earlier user there. Nothing deleted it when the call
    threw, and a later start on that storage restored the user. The move now reads the storage it could not
    write to and deletes the session when it is one the move wrote; a storage that cannot be read then is
    emptied. Only a delete that fails is owed. The call throws the error of the write, as before.
  - `signOut()` after a sign-in whose write the storage refused, when another instance of the process had read
    the storage in between (its `restore()`): the session of the earlier user stayed stored, and the next start
    restored it. After a refused write, what a read shows no longer counts as "the session of another user" when
    it is of a user this instance may have left on that storage itself (stored, restored or taken over from
    another tab since its last successful delete there). A session that another instance wrote there, or that a
    read shows for any other user, is left alone as before. That set is emptied when this instance learns that
    the storage holds a session it did not leave there (a write of its own dropped for the session another
    instance stored, a session taken over from another tab): the same user stored there again later by another
    instance is left alone.
  - A delete owed without a user (`setPersistence(none)` whose delete of the local storage was refused, a
    `signOut()` with nobody signed in) is not given up for a session that a read showed there: that
    session may be the very one the delete was for. Only a session written there since stops it.
  - With two storages (local and session) the client knew what one of them held at a time: a call on one made it
    forget the other, and what it does not know it treats as its own. A `setPersistence`, or the retry of an owed
    delete, could then delete the session another instance or tab had stored there meanwhile. It now keeps what it
    knows of each storage object (of each file for `FileAuthStorage`).
  - `deleteCurrentUser()` in flight at `dispose()`: the backend deleted the account, the session stayed stored,
    and the next start restored a user that no longer exists. The call now looks at the storage in use, at the
    storage a move had written to and at the storages with an owed delete, and deletes the session of that
    account where it finds it; a session of another user stays. A storage that cannot be read is left alone, and
    the call throws the error of the read. The storages are looked at also when the sign-out of the call
    itself threw (a refused delete); that error is the one thrown.
  - `deleteCurrentUser()` now tries the owed deletes again, as `signOut()` does, and throws while one fails:
    a session of the deleted account in a storage no longer in use does not stay.

  What else changes: a move whose write is refused calls `read` (and `write(key, null)`) on that storage;
  `deleteCurrentUser()` on a disposed instance calls `read` and `write`, and can throw a storage error, also
  after its own sign-out has completed. Owed deletes are kept by storage object, not by `==`.

  Known, and left as they are (each has a test named ACCEPTED):
  - `dispose()` closes the HTTP client the instance created, so a `deleteCurrentUser()` in flight then throws
    `network-request-failed` and the session stays stored, although the backend may have deleted the account.
    Pass `httpClient:` to the constructor to have the call finish.
  - When a new instance has signed the same uid in again before the answer of `accounts:delete` arrives (a custom
    token, an import), its session is deleted too.
  - After a refused write of a move, a session of the same user that another instance or tab stored in the target
    is deleted with it; and when the target cannot be read it is emptied, whoever's session it holds.
  - Two storage objects over one store that are not the same object (and not a `FileAuthStorage` of one file) are
    two storages to the client: one instance can delete what another stored through the other object.

## 0.5.3

- Security: more cases in which the storage kept a session, or a tab stayed signed in, after a sign-out:
  - `setPersistence` or `setStorage` while another tab signed out, when this tab had not taken that sign-out over
    yet (the read for its event was still under way, or the event was not delivered) at the moment the move
    ended: the tab stayed signed in, with the session in the new storage, and a reload restored it. The move now
    reads the storage it leaves once more after it has written to the new one, and takes over a sign-out or
    another user it finds there; the session it had written is deleted, and when the new storage refuses that
    delete the call throws and the delete is owed. A session of the same user with other tokens does not replace
    the one that is moved.
  - Two `setPersistence` (or `setStorage`) calls that overlap, for example `session` then `none` without
    awaiting the first: the second left from the storage the first was leaving, and the session stayed in the
    storage of the first. The moves of one instance now run one after the other, in the order of the calls; the
    instance ends on the storage of the last call, which alone holds the session. An error of one move is
    thrown by that call only.
  - `signOut()` after a sign-in whose write the storage refused and a `restore()`: the session of the earlier
    user stayed stored, the sign-out returned normally, and the next start restored that user. The delete is now
    sent. Also when the `restore()` was reading that storage while a `setPersistence` or `setStorage` moved away
    from it: the move now deletes the session of the earlier user.
  - `signOut()` during a `setPersistence` or `setStorage`: it could return while the storage the move was going
    to still held the session, until the move deleted it. It now returns after the move, with both storages
    empty; when the move could not delete, the sign-out throws and the delete is owed. The same holds for
    `deleteCurrentUser()` and for a sign-out the backend forces (a revoked refresh token, a disabled account):
    the call returns, or throws the error of the backend, after the move.

  What else changes: while a move reads the storage it leaves, the other storage calls of the same key wait (a
  `signOut()` issued then returns after that read); a storage whose read never returns holds them, as one whose
  write never returns already did. A move that waited for an earlier one throws `FirebaseUserAuthDisposedError`
  and does nothing when the instance was disposed meanwhile. A custom storage whose `write` awaits a
  `setPersistence` or `setStorage` of the same instance now waits for itself and never returns.

## 0.5.2

- Security: a sign-out could return normally while the storage kept the session of an earlier user, which the
  next start of the app restored. The calls on the storage run one after the other, and a sign-out spares a
  session that another instance on the same storage has stored since; in the cases below that rule spared a
  session nobody held any more. Now the delete is sent, and when the storage refuses it the call throws and the
  delete is owed, as for any refused sign-out:
  - `signOut()` (also `deleteCurrentUser()` and a sign-out the backend forces) issued before the write of a
    sign-in had its turn, for example while a slow write of the user before was still in the storage. Also when
    `dispose()` follows the `signOut()`, and when the slow write was that of an instance disposed since.
  - `setStorage` or `setPersistence` during which another tab signed out: the session the move had already
    written to the new storage stayed there.
  - `setStorage` or `setPersistence` during which a sign-in happened and whose second write the new storage
    refused: the call threw, the session of the earlier user stayed in the new storage, and no later call
    deleted it. Its delete is now owed, and the next `signOut()`, `restore()` or `setStorage` makes it.
  - `restore()` called right after `signOut()` without awaiting it, on a slow storage: the restore loaded the
    session the sign-out was deleting and stored it again. Such a restore now loads nothing.

  Two outcomes change for apps with several instances on one storage key and one storage object. When a
  sign-out overtakes the write of its own sign-in, a session that another live instance stored just before
  that write is deleted from the storage too. And a `signOut()` that overtakes the read of a `restore()` (the
  two called in one turn, on a slow storage) deletes what the storage holds, also a session another instance
  of the same app stored there. In both cases that instance stays signed in.

## 0.5.1

- While the delete of a sign-out is owed, a sign-out in another tab settles it: the storage reports the change and
  is empty, so nothing is left to delete. Until now the entry stayed. When the same user then signed in afresh in
  another tab, this tab did not follow, and its next delete that the storage accepted removed the fresh session,
  which signed the other tab out. An empty read settles the delete only when the storage reported a change after
  the delete last failed. A change reported earlier does not count, because a storage that keeps the sessions in
  memory after a failed write (the `FallbackStorage` of `firebase_auth_dart_platform`) answers such a read with
  "nothing" while the storage behind it still holds the session. The delete then stays owed, and the next
  `signOut()`, `setStorage` or `restore` tries it again as before. A stored session of the user who signed out is
  still never taken back while its delete is owed.

## 0.5.0

### Breaking changes

- Security: the emulator host (`emulatorHost` of the constructor and of `forApp`, `useEmulator`, `emulatorOrigin`,
  and so `FIREBASE_AUTH_EMULATOR_HOST` when passed on) is read by the one emulator host rule of these packages
  (`EmulatorHost` of `_firebase_transport_dart`), which Cloud Functions and Data Connect use already. The package's
  own parser is gone. The requests are built from the parsed host, never from the given text, so
  `https://identitytoolkit%2egoogleapis%2ecom` no longer passes the production check. Values that were accepted and
  now throw an `ArgumentError`, with what to change:
  - A host under a production domain of Google or Firebase other than `googleapis.com` and `google.com`, which were
    refused already: `run.app`, `appspot.com`, `web.app`, `firebaseapp.com`, `cloudfunctions.net`, `firebaseio.com`,
    `firebasedatabase.app`, `firebasestorage.app`, `googleusercontent.com`, `hosted.app`, `firebase.com`, `goog`,
    `gstatic.com`, `googleapis.cn`, `recaptcha.net`, `crashlytics.com`, `app-measurement.com`,
    `google-analytics.com`. An emulator hosted on Cloud Run (`https://x.a.run.app`) stops working, and there is no
    way to opt out: give it a custom domain, a tunnel, or its IP address.
  - A name with `_` (`firebase_emulators:9099`, a Docker Compose service name): rename the service with `-`, or add a
    network alias without `_`.
  - A bare host without a port (`localhost`, `auth-emulator`): add the port (`auth-emulator:80`), or write the URL
    (`http://auth-emulator`). Only a URL may leave the port out.
  - An IPv6 zone id (`[fe80::1%25en0]:9099`): use an address without a zone, or a name.
  - A port written as `+9099` or `0x237B`: write `9099`.
  - A trailing dot or an empty label (`localhost.:9099`), `%` or a character outside ASCII in the host, brackets
    around something that is not an IPv6 address: write the plain name.
  - An IPv4 address in another spelling than four decimal parts (`127.1`, `0x7f.1`, `2130706433`): write
    `127.0.0.1`.
- A Cloud Workstations host (`*.cloudworkstations.dev`) given without a scheme is reached over `https` (it was
  `http`, which such a host does not serve). A scheme in the value still wins.
- `AuthEmulatorConfig.host`, `emulatorOrigin` and the warning show the host in lowercase and an IPv6 address in its
  shortest text (`[0:0:0:0:0:0:0:1]` reads `[::1]`). `emulatorHost` still returns the text as given, and
  `AuthEmulatorConfig.port` is still null for a URL without a port.
- The `ArgumentError` of a refused emulator host no longer contains the value (it may hold `user:password@`): its
  `invalidValue` is null and its message is the rule that failed, for example `emulator host: expected host:port`.

### Other changes

- Security: while the delete of a sign-out is owed (the storage refused it, `signOut()` threw), a session that an
  `ObservableAuthStorage` reports as changed in another tab is not taken back when it is the session of the user
  who signed out (or any session, when the user is not known). The delete is tried again instead. Until now the
  next change event, for example the token refresh of another tab, signed that user in again in the tab that had
  signed out. A sign-in of another user in another tab is followed as before.
- Security: a sign-out the backend forces (a revoked or expired refresh token, a disabled or deleted account)
  throws the error of the backend (`user-token-expired`, `user-disabled`) also when the storage refuses the delete
  of the session. Until now the error of the storage replaced it. The delete is owed and tried again at the next
  `signOut`, `setStorage`, `setPersistence` or `restore`, and a warning is logged without the text of the storage's
  error. `signOut`, `deleteCurrentUser`, `setStorage` and `setPersistence` still throw the error of the storage.
- Security: a `signOut()` issued while the delete of another `signOut()` is still under way (a double tap on "Sign
  out") no longer returns normally when the storage refuses that delete. It waits for the delete, tries a failed one
  again and throws the error of the storage when it fails again, so both calls report it. Until now the first call
  threw and the second reported the sign-out as done.
- While the delete of a sign-out is owed, a session of another user that another tab stores over it settles the
  owed delete: the storage no longer holds the session that was to be deleted. Until now the entry stayed, and the
  tab refused to follow a fresh sign-in of the first user in another tab until its own next sign-out or write. The
  session left by the refused sign-out is still never taken back while its delete is owed, and an owed delete of a user not known is kept.
- New dependency: `_firebase_transport_dart` `^0.1.3`. The lower bound of `http` is therefore 1.6.0.
- Removed the package's private copy of the loopback rule.

## 0.4.6

- New: `AuthPersistence` (`local`, `session`, `none`) and `FirebaseUserAuth.setPersistence`, the `setPersistence` of
  the JS SDK and of FlutterFire. `local` is the `storage` of the constructor or of `forApp`, `session` their new
  `sessionStorage` (memory when none is given), `none` memory of the instance: no session is written to a storage
  the app gave, and an instance that starts on `none` or switches to it deletes the session from the local storage
  (fail closed; a failed delete is tried again by the next `restore`, `signOut` or `setStorage`). The new `persistence` parameter picks the one the instance starts on and restores from. Without them
  nothing changes. `setStorage` stays for any other storage.
- New: `FirebaseAuthException.appName`, the JS SDK's `customData.appName`: the name of the app on every
  `FirebaseAuthException` that a method of an instance made by `forApp`, or of its `MultiFactorResolver`, throws. Null
  for an instance made with the constructor. An exception of a subclass of your own is passed on as it is. `setStorage`,
  `setPersistence`, `authStateReady` and `dispose` throw storage errors and `FirebaseUserAuthDisposedError`, never a
  `FirebaseAuthException`, and are not wrapped.

## 0.4.5

- **`getAccessToken` waits for a `restore()` under way** when nobody is signed in yet, instead of throwing
  `FirebaseNoSignedInUserException` at once: a Storage request, a Realtime Database connection or a Firestore
  listen issued while the stored session is read now carries the restored user. A storage read that never
  returns holds those requests. `uid` is still null until the restore ends, so a Firestore **write** issued
  before that is queued for no user: await `authStateReady()` before the first write of a start.

## 0.4.4

- **Security: a write in flight at `dispose()` can no longer replace or delete the next user's session.** The
  reads and writes of the stored session of every `FirebaseUserAuth` in the process (an isolate) on one storage
  key now run one after the other, in the order they were issued, whatever storage object they go through (a
  new `FallbackStorage` of `firebase_auth_dart_platform` for each instance included). Two reads of an
  `ObservableAuthStorage` are not ordered: the one that takes over a session another tab stored, and the one
  before a token refresh or profile change is written; a sign-in or sign-out that comes in between drops what
  they read. Before, a sign-in, sign-out or token refresh write that was still under way when the instance was
  disposed could land after the next instance had signed in another user: the earlier user was stored in place
  of the later one, or nobody was.
  Two storages with the same key now also wait for each other: a storage call that never returns holds up
  the later calls on that key.
- **Correction to 0.4.3**, which said that a call finishing after `dispose()` starts no write: `setStorage` under
  way at `dispose()` still wrote to the new storage and then deleted the session from the old one, possibly the
  next instance's. It now throws a `FirebaseUserAuthDisposedError` and writes nothing more; the session may then be
  in both storages, or in the old one only. A write that the storage has already started at `dispose()` can
  still land, now before anything a later instance on the same key reads or writes; a session write still
  waiting for its turn is dropped (a delete still goes ahead).
- **`signOut()` during `restore()`**: it waits for the restore and then signs the restored user out and deletes the
  stored session (it returned at once and the restore then signed the user in, for example during the restore
  that `firebase_auth_dart_platform` starts at once). When the read of the restore failed, `signOut()` deletes the
  stored session all the same (nobody is signed in, but a session may be stored), and throws when that delete
  fails. A sign-in that completes during a restore wins: the session read is not loaded. A sign-in that fails
  (a wrong password, offline) does not stop the restore.
- **A failed delete is owed.** When `signOut` (or the delete from the old storage in `setStorage`) fails, the next
  `signOut` (also with nobody signed in), `restore` and `setStorage` try the delete again and throw while it fails;
  a second `signOut` completed silently before. A successful write of a session to that storage drops the owed
  delete, so a later retry does not delete the user who signed in since.
- A sign-out, and a write of a token refresh or profile change, leaves the stored session alone when the storage
  is known to hold another user (another instance in the process signed in since). After a write that failed,
  or after a read of an `ObservableAuthStorage` outside that order (a session another tab stored), what the
  storage holds is not known: the sign-out deletes, and the refreshed session is written.
- **New: `FirebaseUserAuth(isCurrent: ...)`**, optional. When given, it is asked wherever the instance checks that
  it is not disposed (`getAccessToken`, the sign-ins and account operations, `currentUser`, `uid`, `refreshToken`)
  and before every event of its streams; the first `false` (or a throw) disposes the instance, already for the
  call that asked. A client whose app is gone then serves no user, no token and no event, and a new listener of
  `authStateChanges()` or `idTokenChanges()` gets null. It also writes and deletes no stored session from then on,
  also for a call under way: a sign-in that finishes then throws a `FirebaseUserAuthDisposedError` and stores
  nothing, and a refresh that ends the session deletes nothing. When the `false` comes in a listener of a stream
  event, the instance is disposed at once and the sign-out event and the end of the streams follow in a microtask.
  Without it nothing changes. Also, a listener of those two streams that starts on a disposed instance now gets
  null before the stream ends, and a sign-in that finishes after `dispose()` throws a
  `FirebaseUserAuthDisposedError` (it threw `cancelled`).
- `FileAuthStorage`: two objects over the same file (by its absolute path) write one after the other, so a
  delete of one key by one object is not undone by a write of another key by the other.

## 0.4.3

- The app's `FirebaseOptions.apiKeyHeaders` (an API key limited to an Android or Apple app) are sent with the API key
  by `FirebaseUserAuth.forApp`, or the new `apiKeyHeaders` parameter of the constructor, to Google and not to the
  emulator. Nothing is sent by a browser build.
- **Security: a disposed `FirebaseUserAuth` gives no token.** After `dispose()`, `getAccessToken` throws a
  `FirebaseUserAuthDisposedError` at once (it kept answering, and refreshing, for the last session), also when
  the instance is disposed while the token is refreshed; `currentUser`, `uid` and `refreshToken` are null, and
  `onTokenChanged` emits a sign-out before it ends when a user was signed in. A service that still holds the
  instance as its token provider (for example after the FlutterFire app of `firebase_auth_dart_platform` was
  deleted) now fails its requests instead of sending them for a session nobody follows. The session stays in
  the storage, as before.
- **Security: a call that finishes after `dispose()` starts no write of the session.** A token refresh that was
  under way at `dispose()` and came back with a new refresh token wrote its session to the storage (with a
  storage that is not an `ObservableAuthStorage`), over the session of a new instance that may be of another
  user. A write that was already in flight at `dispose()` can still land. No token
  event follows the sign-out event.
- Needs `secure_flow` 0.4.2: the random values (state, raw nonce), the comparison of the nonce and the reading of
  an ID token's claims in Sign in with Apple, the OAuth loopback sign-in and the provider-app sign-in now come from
  `package:secure_flow/crypto.dart`, not from copies in this package.
- **The `nonce` claim of an ID token is read more strictly, and a token that cannot be read is always refused.** A
  token whose header or payload is not base64url without padding, or whose header is not a JSON object, is not
  read as a JWT, and every sign-in that sent a nonce then fails with `missing-or-invalid-nonce`: Sign in with
  Apple, a provider-app sign-in, and now also the code exchange of the OAuth loopback sign-in. Before, the code
  exchange let an ID token that was no JWT pass to the Firebase backend without the nonce check; the only token it
  still lets pass is a JWT without a `nonce` claim, so an encrypted (JWE) ID token is refused there too when
  a nonce was sent. The tokens of Apple, Google and Microsoft are not affected.
- The nonce comparison no longer returns early when the lengths differ. Results are unchanged.
- The emulator warning of `useEmulator` uses the loopback rule of the other packages: `a.localhost`, `127.0x0.0.1`,
  `127.+1.0.1` and parts with a leading zero are not loopback (the warning is printed); `::1` in any spelling is.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.0`, the version this package is developed and
  tested with.
- Documentation: the example relay is in `examples/cloud_functions` (it was `examples/apple_relay`).

## 0.4.2

- Needs `secure_flow` 0.4.1.
- **Security: browser flows on a machine shared with other accounts.** With `secure_flow` 0.4.1 the browser is
  opened with a one-time launch address on the loopback server, not with the authorization URL, so the state, the
  PKCE challenge and the nonce are no longer readable from the process list; and on Linux and macOS the loopback
  server accepts connections of the app's own user id only. Before, another account of the machine could read the
  URL and finish a `linkWithOAuthLoopback` or `linkWithApple` with its own identity, which linked that identity to
  the signed-in user. This covers sign-in, link and reauthentication on every desktop system, not only sign-in on
  Linux as the docs said. A presenter of your own now gets the launch address; open it as it is.
- `linkWithOAuthLoopback` and `linkWithApple` (through a relay) run only where the connection can be checked (Linux
  with a readable `/proc/net`, macOS with `/usr/sbin/lsof`) and on Windows, Android and iOS. Anywhere else, or where the lookup fails
  (a macOS app with the App Sandbox), they throw `operation-not-supported-in-this-environment` before the browser opens: sign in with the
  provider first, then link from a session where the check works. Sign-in and reauthentication still run there; the
  answer is held until 15 seconds after the launch. `linkWithApple` with the native sheet is not affected.
- `authorizeWithOAuthLoopback` and `authorizeWithApple` take `requireAccountCheck` (default false): with true the
  flow runs with `runWithAccountCheck` of `secure_flow` 0.4.1. Pass true when you link the result yourself with
  `linkWithCredential`: the flow is then refused like `linkWithOAuthLoopback` where the connection cannot be
  checked. The two link methods set it through this public parameter; the package no longer imports a private
  library of `secure_flow` for it. The refusal's `cause` is the `SecureFlowRefused` (`accountCheckUnavailable`).
- A browser flow that something else took part in (a second fetch of the launch address, a request from another
  account or from an address that is not 127.0.0.1 or ::1) ends with `argument-error`, whose `cause` is the
  `SecureFlowRefused`. A request to another path of the loopback server gets a 404 and the flow goes on, as before.
- A browser flow takes the answer no sooner than 3 seconds after the launch address was fetched, so a sign-in that
  the provider completes at once returns up to 3 seconds later.
- `authorizeWithOAuthLoopback`: the message of the `invalid-credential` for an `exchangeCode` that throws names the
  type of the error only (its text can hold a URL or an answer of your server); the error itself is the `cause`.
- Docs: `AppleSignInResult.idToken` says what was checked on each path. Through the relay: the issuer, the audience,
  the expiry and the nonce. Through a provider app (the native sheet): only the `nonce` claim. The signature, and
  with it the issuer, the audience and the expiry, is for whoever accepts the token to verify. No change in
  behaviour.
- Tests: `authorizeWithApple` through a provider app refuses an ID token with the nonce of another sign-in, or with a
  nonce that is not a string (`missing-or-invalid-nonce`). The check was there; only a missing nonce was tested.
- Security, docs: `signInWithFacebookDevice` and the README document device-code phishing (RFC 8628, section 5.4):
  the client token is public, so anyone can start a device sign-in for the Meta app and send its code to a user with
  Facebook's real page. Turn on "Login from Devices" only for a Meta app that needs it, show the app's name and a
  caution next to the code (`FacebookDeviceFlow(appName:)` of `secure_flow` 0.4.1; the caution is in the text of
  every `DeviceCode`, with or without a name), and show which account signed in.
- `OAuthLoopbackProvider` refuses a `facebook.com` provider without `exchangeCode` whatever the case of the provider
  id (`Facebook.com` passed before).
- Docs: `OAuthLoopbackProvider` is not to be extended or implemented. It is not `final` yet because it was published
  without the modifier; it becomes `final` in the next breaking release.

## 0.4.1

- Needs `secure_flow` 0.4.0.

- The loopback sign-in's PKCE pair comes from `secure_flow`'s `Pkce.generate()` (a 43-character
  verifier, was 64; `S256` as before). No other change.
- `FirebaseAuthException.errorCode`: the `code` as the new enum `AuthErrorKind` (`AuthErrorKind.fromCode`), for a
  `switch`; a code the enum does not list is `AuthErrorKind.unknown`. `code` and the `AuthErrorCode`
  constants stay. `AuthErrorKind` also lists `invalid-refresh-token`, and `AuthErrorCode` has the new constant
  `invalidRefreshToken`. New values of `AuthErrorKind` may be added in any minor release: a `switch` over it needs a
  `default` (or wildcard) branch.
- `errorCode` is a new member of `FirebaseAuthException`; a class that implements it must add it.
- Lower camel case names. `ProviderId` and `SignInMethod` are the constants to use: the `PROVIDER_ID` and
  `*_SIGN_IN_METHOD` constants of the provider classes are deprecated, and so is
  `AppleAuthProvider.credentialWithIDToken` in favour of `credentialWithIdToken`. Both keep working.
- `OAuthProvider` has a `const` constructor, and `OAuthProvider.credential` builds the credential once.
- The docs of `userChanges`, `authStateChanges`, `idTokenChanges`, `onTokenChanged` and `ObservableAuthStorage.changes`
  say whether the stream is broadcast and whether it replays.
- Sign in with Apple everywhere: `FirebaseUserAuth.signInWithApple`, `linkWithApple` and `reauthenticateWithApple`,
  and `authorizeWithApple` (Apple's tokens with a ready credential, without signing in; `AppleSignInResult`). They use
  a provider app for `apple.com` when one is given or registered (the native sheet of `secure_flow_flutter` on iOS
  and macOS), and otherwise `AppleWebFlow` of `secure_flow` through the `AppleRelay` the app passes (Windows, Linux,
  the command line). A raw nonce is made for each sign-in; its SHA-256 goes to Apple and the raw value to Firebase.
  Without a relay or a provider app, `canSignInWithApple(...)` is false and every one of them throws
  `operation-not-supported-in-this-environment` before anything is shown. Errors: `user-cancelled`, `timeout`,
  `missing-or-invalid-nonce`, `invalid-oauth-response` (the `cause` is the `AppleWebFailure`), `argument-error`.
  Needs `secure_flow` 0.4.0.
- `FirebaseUserAuth.revokeToken(code, redirectUri:)`: the redirect URI the code was issued for, sent as
  `redirectUri`; pass `AppleSignInResult.redirectUri` (the relay's return URL) for a code from the relay. A code of
  the native sheet has none: leave it out. Reauthenticate right before deleting an account and revoke that code;
  never store a code.
- A generic `OAuthLoopbackProvider` (and `.oidc`, `.discover`) for `apple.com` throws an `ArgumentError` when it is
  made: Apple never redirects to `127.0.0.1`, and its code exchange needs the Apple private key. The message points
  to `signInWithApple`.
- `secureFlowErrorsToAuth` maps an `AppleWebFailure`. Re-exports `AppleRelay`, `AppleWebFlow`, `AppleWebResult`,
  `AppleWebUser`, `AppleWebFailure` and `AppleWebFailureReason` of `secure_flow`.
- `OAuthLoopbackProvider.facebook(clientId:)`: Facebook through a provider app (Facebook's SDK, such as
  `FacebookSignInPresenter` of `secure_flow_flutter_facebook`). It sends the raw nonce to Firebase with the Limited
  Login ID token of iOS, and takes `acceptAccessTokenOnly` for the access token of Android's classic login, which goes
  without a nonce. It is for provider apps only: Facebook's code exchange needs the app secret, so a sign-in whose
  presenter is not a Facebook provider app fails with `operation-not-allowed` before anything is shown.
- A generic `OAuthLoopbackProvider` for `facebook.com` (exact provider id) without `exchangeCode` throws an
  `ArgumentError` when it is made, with or without a client secret: Facebook's code exchange needs the app secret.
  The message points to `OAuthLoopbackProvider.facebook()`, `signInWithFacebookDevice` and `exchangeCode`.
- The raw nonce now goes to Firebase only with an ID token: a credential of an access token alone carries none. A
  provider app's ID token is refused (`missing-or-invalid-nonce`) when the provider sends the nonce to Firebase but
  the sign-in has none.
- A provider app's failure (`ProviderAppException` of `secure_flow`, such as the Sign in with Apple presenter of
  `secure_flow_flutter`) becomes a `FirebaseAuthException` with the presenter's message and the original error as
  `cause`, instead of escaping as it was: `missing-or-invalid-nonce` for a nonce mismatch (as for the loopback flow),
  `argument-error` for an invalid request, `internal-error` otherwise. A cancelled flow's `user-cancelled` message is now
  "The sign-in was cancelled." (it can be the person's cancel in a provider app, not only the app's). Needs `secure_flow`
  0.4.0, which adds `ProviderAppException`.
- `FirebaseUserAuth.signInWithFacebookDevice(flow, presenter:, environment:, timeout:, cancel:)`: Facebook sign-in for
  desktop apps and command line tools through Facebook Login for Devices (`FacebookDeviceFlow` of `secure_flow`), then
  `signInWithCredential` with the access token. Errors: `timeout` (the code expired or the wait ended),
  `user-cancelled` (the app cancelled), `network-request-failed`, `invalid-oauth-response` (the `cause` is the
  `FacebookDeviceFailure`; its reason `deviceLoginDisabled` means Login from Devices is off). Pass the client token,
  never the app secret: both have the shape `<app id>|<value>`, so this API cannot tell them apart. A secret in an app
  binary is exposed to anyone with the binary. Needs `secure_flow` 0.4.0.
- Re-exports `FacebookDeviceFlow`, `FacebookDeviceToken`, `FacebookDeviceFailure`, `FacebookDeviceFailureReason`,
  `facebookGraphApiVersion`, `DeviceCode`, `DeviceCodePresenter`, `DeviceCodeCallbackPresenter`, `DeviceHttpPost`
  and `DeviceHttpResponse` of `secure_flow`.

- `secure_flow`'s timeout (since its 0.3.0) bounds the code exchange of a loopback sign-in too: when the exchange
  runs past the timeout of `signInWithOAuthLoopback` or `authorizeWithOAuthLoopback`, the sign-in fails with
  `timeout`. Its message now says so ("no sign-in redirect came back, or the code exchange did not finish in
  time"); it used to name only the redirect.
- `OAuthLoopbackProvider.discover` reads the document with `OidcDiscovery` of `secure_flow`; its own request is
  gone. What changes: the document's `issuer` must equal the requested issuer exactly (a trailing `/` counts;
  before, trailing slashes were ignored); the issuer must be `https` (plain `http` on `127.0.0.1` and `::1` is no
  longer accepted here, pass the endpoints to `.oidc` instead); redirects are not followed; the body may be at
  most 64 KiB. Without `httpClient`, documents are cached for the program (`OidcDiscovery.standard`) while their
  `Cache-Control` or `Expires` says they are fresh, then revalidated with a conditional GET; a failed
  revalidation fails the call instead of using the stale copy. The new `discovery` parameter takes an
  `OidcDiscovery` of your own (a `FileOidcConfigurationCache` at a path you choose, for example). The
  `FirebaseAuthException` keeps the `OidcDiscoveryException` as its `cause`.
- Re-exports `OidcDiscovery`, `OidcConfiguration`, `OidcDiscoveryException`, `OidcDiscoveryFailureReason`,
  `OidcConfigurationCache`, `OidcCacheEntry`, `MemoryOidcConfigurationCache`, `FileOidcConfigurationCache`,
  `OidcHttpGet` and `OidcHttpResponse` of `secure_flow`.

- `FirebaseUserAuth` logs only the runtime type of an App Check provider's error
  (`Error while retrieving App Check token: StateError`). It logged the error's text, which is written by the
  provider and may quote a token. The request is sent as before.

## 0.4.0

- Breaking: the package re-exports `secure_flow`, which is now 0.2.0 (new enum values in
  `SecurePresenterKind` and `RecaptchaAction`); exhaustive `switch` statements over them need the new cases.

- `PhoneAuthCredential.toJson` and `PhoneAuthCredential.fromJson`, in the JSON format of the JS SDK's `toJSON` and
  `fromJSON`: a verification id with its code, or a temporary proof with its phone number (the `credential` of
  `credential-already-in-use`). As in the JS SDK, empty values are left out and read back as missing, and
  `fromJson` returns null when all four values are missing; it also returns null for JSON that is not a map or a
  value that is not a string. `toString` still shows none of the values.
- `MultiFactorResolver.session`: a `MultiFactorSession` of type `MultiFactorSessionType.signIn` that wraps the
  pending credential of the sign-in (`resolver.session` of the JS SDK). It is opaque: no member, `toString` or JSON
  form shows the credential. `MultiFactorSessionType` has the two kinds of the JS SDK, `enroll` and `signIn`, so
  that a `switch` over it stays exhaustive; this package makes no `enroll` session yet (its enrolments use the
  signed-in user).
- The `fromJson` of `EmailAuthCredential`, `OAuthCredential` and `PhoneAuthCredential`, and
  `OAuthProvider.credentialFromJson`, throw a `FormatException` without the text for text that is not JSON. The
  decoder's exception kept the whole text, with its password, token, SMS code or temporary proof, and printed it.
  form shows the credential.
- reCAPTCHA Enterprise, as the JS SDK does it: `FirebaseUserAuth.initializeRecaptchaConfig()` reads
  `v2/recaptchaConfig` (the Enterprise site key and the `ENFORCE`/`AUDIT`/`OFF` state of `EMAIL_PASSWORD_PROVIDER`
  and `PHONE_PROVIDER`, per tenant) into a `RecaptchaConfig`, and `recaptchaConfig` returns it. With a token source
  passed as `recaptchaEnterprise` (constructor and `forApp`), the password sign-in and sign-up, password
  credentials, and the password reset and email link emails carry `captchaResponse` (`captchaResp` for the
  emails), `clientType` and `recaptchaVersion` when the provider is protected, and are sent again with a token
  after `missing-recaptcha-token`. SMS requests with a reCAPTCHA v2 proof read the configuration first, send the
  Enterprise token when the phone provider is protected, fall back to the v2 token under AUDIT after
  `missing-recaptcha-token` or `invalid-app-credential`, and otherwise send the v2 token with
  `captchaResponse: NO_RECAPTCHA`. A failing source is asked again after the configuration is read again; if it
  still fails under AUDIT (not a timeout, cancel or overtaken check), the SMS goes with the v2 token and a
  password request with `NO_RECAPTCHA`, as in the JS SDK, while ENFORCE throws. The token never shows in an
  error. Without a source nothing changes. Tested against a fake backend; not run against a real project.
- `RecaptchaEnterpriseRequest` carries the Enterprise `siteKey` (null before the configuration is read) and the
  `languageCode`; `RecaptchaAction` has `signInWithPassword`, `signUpPassword` and `getOobCode`.
- `AppVerification.recaptchaV2Loopback()` works on the web: `secure_flow` runs the widget in the app's page there.
  A `RecaptchaFailure` of a widget becomes `internal-error`, `network-request-failed` or `missing-app-credential`.
- Cross-tab sync on the web, as in the JS SDK. `ObservableAuthStorage` is an `AuthStorage` with
  `changes(key)`, a stream that emits when someone else (another tab) changed the key; `WebAuthStorage`
  (the browser's `storage` event), `IndexedDbAuthStorage` (a `readonly` read every `pollInterval`, 800 ms by
  default, while the stream is listened to) and `BestWebAuthStorage` (whichever storage it chose) implement it.
  The writes of the object itself never emit. The polls stop when nobody listens and at `close()`, also
  `BestWebAuthStorage.close()`, and pause while the page is in the back/forward cache.
- `FirebaseUserAuth` follows an `ObservableAuthStorage` while it uses it: a sign-out in another tab signs it out,
  another user signed in there becomes its user, and new tokens or data of the same user are taken over (the ID
  token stays until the next refresh, which uses the stored refresh token). `authStateChanges`, `idTokenChanges`,
  `userChanges` and `onTokenChanged` emit as for a sign-in or sign-out here; the `beforeAuthStateChanged`
  callbacks do not run. It never writes back what it read. Before it stores an update of the user's session (a
  rotated refresh token, new user data), it reads the storage and takes over a sign-out or another user stored
  there instead of writing over it, so a sign-out in one tab is no longer undone by another tab's next write.
  The JS SDK writes the adopted user back to the persistence; this client does not. Other storages behave as
  before.
- `BestWebAuthStorage`: the read of a key marked by a write made without IndexedDB copies the state from
  `localStorage` to IndexedDB and now keeps the `localStorage` copy (only the marker goes), so that a tab that
  chose `localStorage` is not signed out when a tab on IndexedDB follows its write. A copy, once there, follows
  the writes made with IndexedDB (a sign-out deletes it), and an unmarked copy is deleted at a read only when it
  differs from IndexedDB. When `localStorage` cannot be read for a marked key, the read throws an
  `IndexedDbAuthStorageException` (`migrate`) instead of returning null, which read as a sign-out.
- `FirebaseUserAuth` reads a change made in another tab only after its own pending writes of the session have
  finished, so a sign-out or sign-in of this tab whose write is still in flight is not replaced by the value that
  write replaces, whatever the storage's ordering of reads and writes.

## 0.3.2

- `FirebaseUserAuth.refreshToken`: the refresh token of the signed-in user's session, null when signed out; it
  follows the server's rotation. It is not a field of `AuthUser` (JS has `User.refreshToken`), so a user that is
  printed or serialized never carries it.
- Phone sign-in, with the names of the iOS SDK: `FirebaseUserAuth.verifyPhoneNumber(phoneNumber, appVerification:)`
  sends the SMS code (`v1/accounts:sendVerificationCode`, with the reCAPTCHA v2 or Enterprise token of the
  `AppVerification`, or none for the emulator) and returns the verification id; `PhoneAuthProvider.credential(
  verificationId:, verificationCode:)` makes a `PhoneAuthCredential` that `signInWithCredential`,
  `linkWithCredential`, `reauthenticateWithCredential` and the new `updatePhoneNumber` take
  (`v1/accounts:signInWithPhoneNumber`). The app asks for the code with its own field. A number that another
  account has is `credential-already-in-use` (also from `PHONE_NUMBER_EXISTS`), whose `credential` is a
  `PhoneAuthCredential` of the backend's temporary proof that signs in to that account, as in the iOS SDK; a
  reauthentication with a number of no account or another account is
  `user-mismatch`. `verifyPhoneNumberInteractively` does both steps for a program without a code field: the
  reCAPTCHA page and a `CodeEntryFlow` of `secure_flow` (VM only). Tested with unit tests against a fake backend;
  not run against the emulator or a real project.
- The phone errors map to the codes of the JS SDK and FlutterFire: `INVALID_CODE`, `INVALID_SESSION_INFO`,
  `SESSION_EXPIRED` and `CODE_EXPIRED`, `MISSING_CODE` (`missing-verification-code`), `MISSING_SESSION_INFO`,
  `INVALID_PHONE_NUMBER`, `MISSING_PHONE_NUMBER`, `QUOTA_EXCEEDED`, `TOO_MANY_ATTEMPTS_TRY_LATER`,
  `MISSING_APP_CREDENTIAL`, `INVALID_APP_CREDENTIAL` and `CAPTCHA_CHECK_FAILED`. An empty number, verification id
  or code fails before anything is sent. No error of a phone request holds the phone number, the verification id,
  the SMS code or the reCAPTCHA token: they are cut from the message, and `phoneNumber` and `serverResponse` are
  left empty.
- SMS second factors: `FirebaseUserAuth.startPhoneEnrollment(phoneNumber, appVerification:)` sends the code and
  returns the verification id, `finalizePhoneEnrollment(credential, displayName:)` enrols the factor
  (`v2/accounts/mfaEnrollment:start` and `:finalize` with the phone fields), and `MultiFactorResolver` gets
  `startPhoneSignIn(enrollmentId:, appVerification:)` and `resolveSignInWithPhone(credential)`
  (`v2/accounts/mfaSignIn:start` and `:finalize`). `unenrollMultiFactor` removes SMS factors as before. An account
  with SMS factors only now gets the default message of `FirebaseAuthMultiFactorException`;
  `unsupportedFactorsMessage` is for factors of an unknown kind. Tested with unit tests against a fake backend;
  not run against the emulator or a real project.
- `IndexedDbAuthStorage`: an `AuthStorage` in IndexedDB for the web (the JS SDK's `indexedDBLocalPersistence`), in
  its own database (`firebase_auth_providers_dart`, store `sessions`; not the JS SDK's format). A write completes
  once its transaction has completed (`durability: 'strict'`); the calls of one instance run in order; each request
  has `requestTimeout` (2.5 s by default) and one that takes longer is aborted with an `IndexedDbTimeoutException`;
  an open or deletion blocked by another connection fails at once. A connection found closed, or a transaction
  aborted by the browser, is opened and tried again once. Only the default database is deleted and created again
  when it exists without the store; another name throws. Errors are `IndexedDbAuthStorageException`s (with an
  `IndexedDbOperation` and the browser's `DOMException` name and message), which carry no stored value.
  `IndexedDbAuthStorage.isAvailable()` probes IndexedDB within the same limit and never throws.
- `BestWebAuthStorage`: IndexedDB, else `localStorage`, else memory, decided once by a probe on its own connection
  (`kind`, a `WebAuthStorageKind`), like `getAuth` of the JS SDK; `close()` closes the connection. With IndexedDB, a
  session of the same key found in `localStorage` (`localStoragePrefix`) is moved at the first read: written, read
  back, then deleted from `localStorage`; a session IndexedDB already has wins and the `localStorage` copy is
  deleted. A write made while `localStorage` or memory holds the sessions leaves a marker in `localStorage` and
  tries to delete the key from IndexedDB, so the next load with IndexedDB keeps that state.
- No cross-tab sync: a sign-out in one tab can be undone by another signed-in tab's next write until it reloads. On
  the Dart VM both constructors throw an `UnsupportedError`. `test/browser/indexed_db_auth_storage_test.dart` and
  `test/browser/web_auth_storage_test.dart` pass in headless Chrome with dart2js and dart2wasm.

## 0.3.1

- The browser flows run on the new package `secure_flow` (a new dependency, `^0.1.0`), whose presenters,
  environment and errors this library re-exports. `authorizeWithOAuthLoopback`, `signInWithOAuthLoopback`,
  `linkWithOAuthLoopback` and `reauthenticateWithOAuthLoopback` take a `presenter` (a `SecurePresenter`) and an
  `environment` (a `SecureEnvironment`); without a presenter, the `OAuthFlow` takes the best one the environment
  offers: a `ProviderAppPresenter` registered for the provider, the system browser on a desktop, an in-app
  browser, the console (only the URL on stderr over SSH or on Linux without a display; a timeout then names the
  `ssh -L` forward that would help). A presenter the flow does not accept (a web view, a provider app for another
  provider) fails with a `FirebaseAuthException` `argument-error`, and no presenter for the environment (Android
  and iOS without one passed) with `operation-not-supported-in-this-environment`; both carry the `SecureFlowRefused`
  or `SecureFlowNoPresenter` of `secure_flow` in the new `FirebaseAuthException.cause`. Before, the flow threw an
  `UnsupportedError` on Android and iOS, where it had no browser launcher. An error of the presenter itself is
  rethrown as it is. `AppVerification.recaptchaV2Loopback` maps them the same way.
- A `ProviderAppPresenter` (the provider's app or SDK; none is part of this package) returns the provider's tokens
  directly: they go to `signInWithIdp` without a code exchange, with the raw nonce in the credential for OpenID
  Connect providers. When a nonce was sent, the ID token must carry it: an ID token without the nonce claim fails
  with `missing-or-invalid-nonce`, like one with another nonce. An access token without an ID token fails with
  `invalid-oauth-response` unless the provider sets the new `OAuthLoopbackProvider.acceptAccessTokenOnly` (off by
  default; such a token has no binding to the request). Tested with a fake presenter only. The redirect URI (`http://127.0.0.1:<port>`), PKCE, the state and
  the nonce are unchanged.
- `AppVerification.recaptchaV2Loopback(presenter:, environment:, timeout:)` serves the reCAPTCHA v2 page with the
  `RecaptchaFlow` of `secure_flow`; a timeout is `timeout`. Its site key comes from `getRecaptchaSiteKey()`.
  Not run against Google.
- `FirebaseUserAuth.useEmulator(emulatorHost)`: sends the later requests to the Auth emulator, for an instance that
  is created before the emulator is known (FlutterFire's `useAuthEmulator`). `emulatorHost` is now a getter.
- Authenticator app (TOTP) multi-factor authentication, for projects on Identity Platform:
  `FirebaseUserAuth.startTotpEnrollment` returns a `TotpSecret` (`secretKey`, `hashingAlgorithm`, `codeLength`,
  `codeIntervalSeconds`, `enrollmentCompletionDeadline`, and `otpauthUri(issuer:, accountName:)` for a QR code),
  `finalizeTotpEnrollment(secret, code:, displayName:)` finishes the enrolment, `unenrollMultiFactor(uid)` removes
  any factor, and the new `AuthUser.enrolledFactors` lists them (read with `accounts:lookup` and stored with the
  session; storage format still version 2). `FirebaseAuthMultiFactorException` has a `resolver`
  (`MultiFactorResolver.resolveSignInWithTotp(code, enrollmentId:)`) that finishes a sign-in or a
  reauthentication; its message now says when the account's only factors are SMS, which this package cannot use
  (the resolver then throws `multi-factor-info-not-found`). `MultiFactorInfo` moved to its own file (same export)
  and reads `enrolledAt` strictly as RFC 3339 with a time zone. The calls go to the Identity Toolkit API v2 as
  JSON. On 2026-11-20 one run against a real Identity Platform project went through enrolment, sign-in with the second factor and removal, with the errors for an unverified email, a wrong code and a missing display name. Tenants and SMS factors were not part of it.

- Browser sign-in for desktop apps and command line tools (VM only): `FirebaseUserAuth.signInWithOAuthLoopback`
  and `authorizeWithOAuthLoopback`, with `OAuthLoopbackProvider.google`, `.oidc` and `.discover`. The system
  browser (through a `presenter`, see the `secure_flow` entry below) runs the authorization code flow with PKCE (S256),
  a random `state` (compared in constant time) and a nonce; the redirect comes back to a one-shot server on
  127.0.0.1 that answers 404 to any other path and is always closed (success, error or `timeout`). The code is
  exchanged at the token endpoint with the client id and secret. Google with a "Desktop app" client needs nothing
  more. The optional `exchangeCode` callback is for a provider that wants a confidential client: it gets the code,
  the PKCE verifier, the redirect URL and the client id (`OAuthAuthorizationCode`), sends them to a server of yours,
  and returns the token endpoint's JSON. It is the counterpart of `serverAuthCode` in `google_sign_in`. The result
  (`OAuthLoopbackResult`) has the provider's tokens and a ready `OAuthCredential`. On the web these throw an
  `UnsupportedError`. New error codes: `timeout`, `user-cancelled`,
  `invalid-oauth-response`, `invalid-oauth-provider`. Only the redirect of this sign-in (its `Host` header and its
  `state`) ends the wait; any other request gets a 400. The code exchange and the discovery request fail with
  `network-request-failed` after 30 seconds. Plain `http` endpoints are accepted only on `127.0.0.1` and `::1`.
- `FirebaseUserAuth.linkWithOAuthLoopback` and `reauthenticateWithOAuthLoopback`: the same browser sign-in, then
  `linkWithCredential` or `reauthenticateWithCredential`. Same arguments as `signInWithOAuthLoopback`; `null-user`
  before the browser opens when nobody is signed in.
- On 2026-11-20, Google sign-in with a Desktop client was run against a real Firebase project: the code was
  exchanged directly with the client secret and PKCE, and the redirect was `http://127.0.0.1:<port>`.
  `exchangeCode` and generic OpenID Connect providers were run only against the fake identity provider of the
  tests.
- `OAuthLoopbackProvider.github`: GitHub sign-in through the loopback helper (PKCE S256, client secret, default
  scopes `read:user user:email`, no nonce; Firebase gets the access token only). Run only against the fake
  identity provider of the tests.
- A backend error ends the session only when it comes with HTTP 400: `invalidatesSession` is false for a 5xx that
  names `TOKEN_EXPIRED`, `USER_DISABLED`, ..., and the user stays signed in.
- When a request with the ID token is rejected with `TOKEN_EXPIRED` or `INVALID_ID_TOKEN`, the token is refreshed
  once to check the session (as in the iOS SDK): the user is signed out only when the refresh says that the session
  ended, and otherwise the request is sent once more with the new token.
- Token lifetimes from the backend are bounded as in the iOS SDK: an `expiresIn` outside of (0, 24 h], missing or
  not a number counts as one hour, an `exp` claim more than 24 h ahead is not trusted, and a proactive refresh
  delay beyond 24 h refreshes right away.
- Every request is bounded by `requestTimeout` (a new named parameter of `FirebaseUserAuth`, 30 s by default): a
  request that takes longer fails with `network-request-failed`, and the next token request tries again. The
  proactive token refresh retries with backoff after any error that does not end the session (a failing storage,
  for example), not only after a `FirebaseAuthException`. A storage that throws on read in `restore` keeps the
  stored session (tested; the behavior was already so).

- `FirebaseUserAuth.revokeToken(authorizationCode)` revokes the Sign in with Apple token of the signed-in user
  with Apple's authorization code (`v2/accounts:revokeToken`, like `revokeToken(withAuthorizationCode:)` of the
  iOS SDK). The user stays signed in. Throws `null-user` when nobody is signed in. Sends the `tenantId` when one is
  set, like the JS SDK's `revokeToken` request. Tested with a fake HTTP client only.
- `FirebaseUserAuth.revokeAccessToken(token)` revokes a Sign in with Apple access token of the signed-in user
  (`revokeAccessToken` of the JS SDK: `v2/accounts:revokeToken` with the token type `ACCESS_TOKEN` and the
  `tenantId` when set). The user stays signed in. Throws `null-user` when nobody is signed in, where the JS SDK
  does nothing. Tested with a fake HTTP client only.
- A storage that fails to write a new session no longer leaves the stored session behind for good: the session in
  memory is the new one (the backend may have replaced the refresh token), the operation throws the error of the
  storage, and the next session change (a token refresh, a reload, a sign-in) writes it again, even when the refresh
  token did not change. The user is not signed out.
- `FirebaseUserAuth.forApp` sets `app.authProvider` even when the `read` of the storage throws, then rethrows: the
  app works signed out, and `restore()` on that instance tries again.
- `signOut` with a storage that fails to delete the session signs the user out in memory (the streams emit null)
  and throws the error of the storage; `restore()` on that instance deletes the stored session again instead of
  signing the user back in. A new instance still restores it until a write succeeds.
- JSON for credentials in the format of the JS SDK: `EmailAuthCredential.toJson`/`fromJson`,
  `OAuthCredential.toJson`/`fromJson` and `OAuthProvider.credentialFromJson` (`toJSON`, `fromJSON` and
  `credentialFromJSON` of the JS SDK). `fromJson` returns null for JSON that is not a credential, as in the JS SDK;
  `credentialFromJson` throws an `ArgumentError`. An email link is written as its code and tenant, as in the JS SDK.
  The JSON holds the credential's password or tokens. Tested with fixtures derived from the JS sources only.
- `FirebaseUserAuth.emulatorConfig` (`AuthEmulatorConfig`: protocol, host, port, options), like the JS SDK's
  `emulatorConfig`; null without an emulator. `emulatorOptions: AuthEmulatorOptions(disableWarnings: true)` on the
  constructor and `forApp`, and `options:` on `useEmulator`, leave out the warning for an emulator off the loopback
  interface. An invalid emulator host stays an `ArgumentError` (the JS SDK's `invalid-emulator-scheme` is a
  `FirebaseAuthException`); a scheme other than `http` or `https` now says so in the message.
- `AuthUser.providerId` (always `firebase`), `UserCredential.operationType` (the new `OperationType` enum:
  `signIn`, `link`, `reauthenticate`, with the JS SDK's strings in `value`) and `AuthUser.toJson()` with the keys of
  the JS SDK's `User.toJSON`, except `stsTokenManager`, `apiKey` and `appName`, which belong to the session.
- On 2026-11-20, a generic OpenID Connect provider was run against a real Firebase project with `discover` and with
  an `exchangeCode` callback, and GitHub with a real OAuth App (`account-exists-with-different-credential`, then
  link and unlink on an existing account). The backend accepts only a token of the GitHub app configured in the
  project, and the callback URL of the app must be `http://127.0.0.1` without a `/` at the end. All of it is in the
  README.
- `FirebaseUserAuth.setStorage(storage)` keeps the session in another `AuthStorage` from now on and moves the
  current one there (`setPersistence` of the JS SDK). The session is written to the new storage first and deleted
  from the old one after; when the write fails, nothing changes.
- `OAuthLoopbackProvider.copyWith(scopes:, customParameters:)`.
- A call after `dispose` throws `FirebaseUserAuthDisposedError`, a `StateError`.
- `FirebaseUserAuth.app`: the app of an instance made by `forApp`; null for one made with the constructor.
- Constants `ProviderId`, `SignInMethod`, `FactorId` and `AuthErrorCode` (the codes of the JS SDK and the five only
  this client has). `MultiFactorInfo.phoneFactorId` and `totpFactorId` are the `FactorId` values.
- `FirebaseAuthException.serverResponse`: the answer of the backend on the errors the JS SDK tags with it
  (`account-exists-with-different-credential`, `credential-already-in-use`, `email-already-in-use`,
  `user-disabled`). It is unmodifiable, and neither it nor the exception prints its values.
- A change of the account (email verification, `verifyBeforeUpdateEmail`, linking, TOTP enrolment and unenrolment,
  email and password updates) is no longer sent a second time when the backend rejects the ID token of the account
  read that follows it.

## 0.3.0

- The complete server error map of the JS SDK (`SERVER_ERROR_MAP` of `@firebase/auth` 1.13.10): the phone,
  multi-factor, reCAPTCHA, `signInWithIdp` and action code settings codes are mapped like the JS SDK maps them
  (`INVALID_CODE` is `invalid-verification-code`, `UNAUTHORIZED_DOMAIN` is `unauthorized-continue-uri`, ...), with
  the JS SDK's messages. Codes that were already mapped are unchanged.
- Fix: an answer with HTTP 200 whose body has an `errorMessage` was taken for a success; it is an error now, like in
  the JS SDK. An answer with `needConfirmation` throws `account-exists-with-different-credential`.
- `FirebaseAuthException` has FlutterFire's `email`, `phoneNumber` and `tenantId`, set for the errors the JS SDK
  tags with the answer (`credential-already-in-use`, `email-already-in-use`, `user-disabled`,
  `account-exists-with-different-credential`).
- Fix: `checkActionCode` threw `internal-error` for an operation the package does not know; it returns it, like the
  JS SDK, as the new `ActionCodeOperation.unknown` with the backend's name in the new `ActionCodeInfo.requestType`.
  **Breaking** for a `switch` over `ActionCodeOperation` without a default: add a case for `unknown` (FlutterFire's
  `ActionCodeInfoOperation` has the same value). `ActionCodeInfo.multiFactorInfo` is the factor of
  `revertSecondFactorAddition`, which now requires it, like the JS SDK.
- The full user record, like FlutterFire's `User`: `AuthUser.providerData` (a list of the new `UserInfo`),
  `metadata` (the new `UserMetadata`: creation and last sign-in time), `phoneNumber`, `tenantId`, and `photoURL`
  (the FlutterFire name of `photoUrl`). Like the JS SDK, every sign-in now reads the account (`accounts:lookup`)
  before it completes, so a sign-in makes two requests; a sign-in whose account cannot be read fails and signs
  nobody in. `reload` reads the same fields.
- The sign-in methods and `reauthenticateWithEmailAndPassword` return a `UserCredential` (FlutterFire's name), which
  is also the `AuthUser` they returned before: `user` and the new `additionalUserInfo` (`AdditionalUserInfo`:
  `isNewUser`, `providerId`, `profile`, `username`). Code that reads the result as an `AuthUser` is unchanged;
  **breaking** only for classes that implement or mock `FirebaseUserAuth` and return an `AuthUser` from these methods.
- The stored session has a version (2) and the whole record. Sessions stored by 0.1 and 0.2 are still restored;
  their user lacks the new fields until `reload`.
- `authStateChanges()` and `idTokenChanges()` (FlutterFire's streams): they start with the current user (after a
  `restore` in progress) and then follow sign-ins of another user and sign-outs, and, for `idTokenChanges()`, every
  new ID token. `userChanges()` is unchanged (it still does not emit the current user when listened to).
- `authStateReady()`, `beforeAuthStateChanged(callback, onAbort:)` (a throwing callback blocks the sign-in, sign-out
  or switch with `login-blocked`) and `updateCurrentUser(user)` (continue the session of a user of another
  instance with the same API key), from the JS SDK. The token stream Firestore follows (`onTokenChanged`) emits as
  before; `updateCurrentUser` is a user switch for it.
- `languageCode`, `setLanguageCode` (FlutterFire) and `useDeviceLanguage()` (JS SDK): the language of the emails
  the backend sends, in `X-Firebase-Locale` of every Identity Toolkit request. The device language is
  `Platform.localeName` on the VM and `navigator.languages` in a browser. New dependency: `web` (already in the
  dependency graph through `http`).
- `tenantId` (Identity Platform multi-tenancy), sent with the requests the JS SDK sends it with (sign-ins, action
  code requests, `createAuthUri`); a sign-in or `updateCurrentUser` of a user of another tenant throws
  `tenant-id-mismatch`, like the JS SDK.
- Email link sign-in: `sendSignInLinkToEmail(email:, actionCodeSettings:)`, `isSignInWithEmailLink(link)`,
  `signInWithEmailLink(email:, emailLink:)`, and `ActionCodeURL.parseLink(link)` (the JS SDK's
  `parseActionCodeURL`, with its Dynamic Link and iOS deep link unwrapping).
- Credentials: `AuthCredential`, `EmailAuthCredential` and `EmailAuthProvider.credential` /
  `credentialWithLink` (FlutterFire names), with `signInWithCredential`, `linkWithCredential` (an email and password
  or an email link to an anonymous user, for example) and `reauthenticateWithCredential`.
  `reauthenticateWithEmailAndPassword` stays, as a shortcut for the latter. New error codes from the JS SDK:
  `provider-already-linked`, `argument-error`, `login-blocked`, `tenant-id-mismatch`.
- Federated sign-in by token exchange: `OAuthCredential` and the providers `GoogleAuthProvider`,
  `AppleAuthProvider` (with `credentialWithIDToken` and its raw nonce), `FacebookAuthProvider`, `GithubAuthProvider`,
  `TwitterAuthProvider`, `MicrosoftAuthProvider`, `YahooAuthProvider` and `OAuthProvider(providerId)` (`oidc.*` and
  any other id), with FlutterFire's names. The app gets the provider's ID or access token itself;
  `signInWithCredential`, `linkWithCredential` and `reauthenticateWithCredential` exchange it through
  `accounts:signInWithIdp` with the request of the JS SDK. `unlink(providerId)` removes a sign-in method.
- `UserCredential.credential` and `FirebaseAuthException.credential`: the provider's credential the backend
  returned, so that `account-exists-with-different-credential` and `credential-already-in-use` can be recovered
  (sign in with the existing method, then link). New error codes: `no-such-provider`.
- `validatePassword(password)` with the new `PasswordPolicy` and `PasswordValidationStatus` (FlutterFire's names):
  the project's (or tenant's) policy is fetched once from `v2/passwordPolicy`, cached, and fetched again after
  `password-does-not-meet-requirements`, like the JS SDK. The Auth emulator does not implement the endpoint.
- Ready-made storages: `FileAuthStorage(path)` on the Dart VM (a JSON file written atomically and owner-only: on
  Linux and macOS it is written in a new staging directory with mode 0700, checked before anything is written, and
  renamed into place with mode 0600; on Windows it inherits the access list of its directory) and `WebAuthStorage.session()` / `WebAuthStorage.local()` in a browser
  (`sessionStorage` / `localStorage`), exported through conditional imports so that the library still compiles
  everywhere (each throws `UnsupportedError` on the other platform). Their documentation says what a stored refresh
  token exposes. `example/persistent_session.dart` uses `FileAuthStorage`. `FileAuthStorage` is exported from the
  main library: **breaking** for an app that declared its own `FileAuthStorage` (as the 0.2 docs and example
  suggested) in another library and imports both, which is now an `ambiguous_import`; rename the class or import
  the package with `hide FileAuthStorage`.
- Fix: a token refresh or an operation of the signed-in user (a profile update, a link, an unlink) that completed
  after another user signed in could write the tokens or data of the previous user into the new session and its
  storage. Each operation now belongs to the session it started in, and its result is dropped once another session
  is installed or the session is cleared. A sign-in that fails or is blocked no longer cancels the operations of the
  signed-in user, and `signOut()` after `dispose()` throws a `StateError` instead of deleting the stored session.
- Documentation: the README, the authentication guide and the API docs cover the new sign-in methods, streams,
  tenants, language, password policy and storages; a new example, `example/linking_and_email_link.dart`.

## 0.2.1

- Fix: signing in (`signInWithEmailAndPassword`, `signInWithCustomToken`) or reauthenticating
  (`reauthenticateWithEmailAndPassword`) with an account that has a second factor threw
  `internal-error` ("did not return tokens"). It now throws a `FirebaseAuthMultiFactorException`
  with the code `multi-factor-auth-required`, like the JS SDK, carrying the `pendingCredential` and
  the enrolled factors (`hints`, a list of the new `MultiFactorInfo`). Signing in with a second
  factor is still not supported. Additive; nothing changes for accounts without a second factor.

## 0.2.0

Breaking: the calls that FlutterFire's `firebase_auth` also has take its arguments. Every change
is in [docs/api_migration_0_2.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/api_migration_0_2.md).

- `FirebaseAuthException` (was `FirebaseAuthProviderException`) extends `FirebaseException`.
- `signInWithEmailAndPassword`, `createUserWithEmailAndPassword`,
  `reauthenticateWithEmailAndPassword`, `sendPasswordResetEmail` and `confirmPasswordReset`
  take named arguments; `userChanges()` is a method.
- Token providers implement `AuthTokenProvider` (was `InternalTokenProvider`) of
  `firebase_app_dart` 0.2.
- New, additive: `ServiceAccountKey` (parses a key file and signs with RS256, the signer of
  `OAuthTokenProvider.serviceAccount`) and `FirebaseUserAuth.emulatorOrigin` (the emulator host
  check of the constructor), for `firebase_admin_dart`. Nothing else changes.

## 0.1.1

Documentation and examples only. The library behaves exactly as in 0.1.0; the only code
change is the version in `FirebaseUserAuth.clientVersion`.

- Doc comments with compiling samples across the public API.
- A rewritten README, and one example per task in `example/`: email and password, account
  flows, custom tokens, a persistent session, a service account, Application Default
  Credentials and wiring into `cloud_firestore_dart`.

## 0.1.0

First version.

- Licensed under Apache-2.0 (see `LICENSE` and `NOTICE`), like `cloud_firestore_dart` and
  `firebase_app_dart`; the `_vm` packages they replace were licensed under BSD-3-Clause.

- `FirebaseUserAuth`: Firebase Auth user sign-in over the Identity Toolkit and Secure Token REST
  APIs (anonymous, email and password, custom token), ID token refresh on demand and ahead of
  expiry, sign-out, `AuthStorage` for the session (in memory by default), Auth emulator support.
  It implements the token provider interface of `firebase_app_dart`, so `cloud_firestore_dart`
  sends the ID token and follows user switches. Every request carries the headers of the JS SDK:
  `X-Client-Version` (`FirebaseUserAuth.clientVersion`), `X-Firebase-gmpid` (the `appId`
  parameter) and `X-Firebase-AppCheck` (the `appCheck` parameter); `forApp` takes both from the
  app.
- `FirebaseUserAuth` account management, ported from the REST-backed operations of the JS SDK:
  `sendPasswordResetEmail`, `confirmPasswordReset`, `verifyPasswordResetCode`, `checkActionCode`,
  `applyActionCode`, `sendEmailVerification`, `verifyBeforeUpdateEmail`, `updateEmail`,
  `updatePassword`, `updateProfile`, `reauthenticateWithEmailAndPassword`, `reload`,
  `deleteCurrentUser` and `fetchSignInMethodsForEmail`, with `ActionCodeSettings`,
  `ActionCodeInfo` and `ActionCodeOperation`. `AuthUser` has `emailVerified`, `displayName` and
  `photoUrl`, stored with the session; `userChanges` also emits after a change of the user's
  data. Error codes follow the JS SDK's map of server codes (an unknown code is its kebab case
  form).
- The Auth emulator host is checked like the Firestore host: user info, a path, a query, a bad
  port and Google hosts throw an `ArgumentError`; `http://` and `https://` URLs are accepted as
  `connectAuthEmulator` takes them, and an emulator off the loopback interface logs a warning.
  The stored refresh token is a credential; the `AuthStorage` docs say how to protect it.
- `OAuthTokenProvider.serviceAccount` and, in `adc.dart`, `applicationDefaultCredentials()`:
  OAuth 2.0 access tokens for servers and command line tools. These bypass security rules.
  The RS256 signer of the service account assertion blinds the message and verifies each
  signature before using it.
- Web-compatible main library (no `dart:io`); `FirebaseUserAuth` was run in Chrome (dart2js and
  dart2wasm) against the Auth emulator.
- Requires Dart 3.8.0 or later.

Verified with unit tests and against the Firebase Auth and Firestore emulators only. Nothing was
run against the real Firebase Auth service or Google's token endpoint.
