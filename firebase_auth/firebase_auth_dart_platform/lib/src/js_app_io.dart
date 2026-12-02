// Off the web there is no JavaScript app: the identity of an app is the object
// of the Dart core.

/// The JavaScript app of [name], or null: always null off the web.
Object? jsAppOf(String name) => null;

/// Whether two answers of [jsAppOf] are the same JavaScript app: never off the
/// web.
bool sameJsApp(Object a, Object b) => false;
