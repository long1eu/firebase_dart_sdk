# Demo keystore

`demo.keystore` signs every Android example of this repository, debug and release (PKCS12, alias `demo`,
password `android`). It is public on purpose: the examples are never published, and a shared key means a build
from any machine has the same SHA-1, the one registered for the examples in the `flutter-sdk` Firebase project
and allowed on its Android API key:

```
SHA-1   B8:16:23:E4:3B:C2:6C:5C:7E:CD:82:AE:EF:88:37:15:2F:03:2A:2A
SHA-256 61:68:B7:E1:20:9C:CC:47:C6:3A:B5:59:F8:01:35:F0:A3:A1:8A:C2:24:12:93:71:A7:E7:C3:88:34:FE:3F:E7
```

Never use it for an app you publish: anyone can sign with it.
