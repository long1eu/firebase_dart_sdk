import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:secure_flow_store/src/linux/libsecret_bindings.dart';
import 'package:secure_flow_store/src/linux/read_rules.dart';
import 'package:secure_flow_store/src/secret_store.dart';

/// `SECRET_SERVICE_NONE`, `SECRET_COLLECTION_NONE`: open without loading
/// collections or items, and without asking to unlock anything.
const int _flagsNone = 0;

/// `SECRET_SEARCH_ALL` without `SECRET_SEARCH_UNLOCK` or
/// `SECRET_SEARCH_LOAD_SECRETS`: every matching item, locked ones too,
/// without a prompt.
const int _searchAll = 1 << 1;

/// `G_BUS_TYPE_SESSION`.
const int _busSession = 2;

/// The name a Secret Service owns on the session bus.
const String secretServiceName = 'org.freedesktop.secrets';

/// The timeout of the calls to the bus daemon, in milliseconds.
const int _busTimeout = 5000;

typedef _Err = Pointer<Pointer<GError>>;
typedef _Str = Pointer<Utf8>;
typedef _P = Pointer<Void>;

typedef _ServiceGetC = _P Function(Int32, _P, _Err);
typedef _ServiceGetDart = _P Function(int, _P, _Err);
typedef _ForAliasC = _P Function(_P, _Str, Int32, _P, _Err);
typedef _ForAliasDart = _P Function(_P, _Str, int, _P, _Err);
typedef _GetLockedC = Int32 Function(_P);
typedef _GetLockedDart = int Function(_P);
typedef _SearchC = _P Function(_P, Pointer<SecretSchema>, _P, Int32, _P, _Err);
typedef _SearchDart = _P Function(_P, Pointer<SecretSchema>, _P, int, _P, _Err);
typedef _UnrefC = Void Function(_P);
typedef _UnrefDart = void Function(_P);
typedef _HashTableNewC = _P Function(_P, _P);
typedef _HashTableNewDart = _P Function(_P, _P);
typedef _HashTableInsertC = Int32 Function(_P, _P, _P);
typedef _HashTableInsertDart = int Function(_P, _P, _P);
typedef _ListFreeFullC = Void Function(_P, _P);
typedef _ListFreeFullDart = void Function(_P, _P);
typedef _BusGetC = _P Function(Int32, _P, _Err);
typedef _BusGetDart = _P Function(int, _P, _Err);
typedef _CallC =
    _P Function(_P, _Str, _Str, _Str, _Str, _P, _P, Int32, Int32, _P, _Err);
typedef _CallDart =
    _P Function(_P, _Str, _Str, _Str, _Str, _P, _P, int, int, _P, _Err);
typedef _VariantNewStringC = _P Function(_Str);
typedef _VariantNewStringDart = _P Function(_Str);
typedef _VariantNewTupleC = _P Function(Pointer<_P>, UintPtr);
typedef _VariantNewTupleDart = _P Function(Pointer<_P>, int);
typedef _VariantChildC = _P Function(_P, UintPtr);
typedef _VariantChildDart = _P Function(_P, int);
typedef _VariantNChildrenC = UintPtr Function(_P);
typedef _VariantNChildrenDart = int Function(_P);
typedef _VariantGetBooleanC = Int32 Function(_P);
typedef _VariantGetBooleanDart = int Function(_P);
typedef _VariantGetStringC = _Str Function(_P, _P);
typedef _VariantGetStringDart = _Str Function(_P, _P);
typedef _ErrorFreeC = Void Function(Pointer<GError>);
typedef _ErrorFreeDart = void Function(Pointer<GError>);
typedef _VariantTypeNewC = _P Function(_Str);
typedef _VariantTypeNewDart = _P Function(_Str);

/// `GList`.
// Used only as a type argument (Pointer<_GList>), which the Dart 3.8 analyzer does
// not count as a reference.
// ignore: unused_element
final class _GList extends Struct {
  external _P data;
  external Pointer<_GList> next;
  external Pointer<_GList> prev;
}

/// Throws the `GError` in an error slot, if any, as a `SecretStoreError`
/// naming the function.
typedef GErrorCheck =
    void Function(Pointer<Pointer<GError>> error, String function);

/// The questions the libsecret store asks after a read found nothing, and
/// after a call failed to reach the Secret Service. Each needs functions
/// that an older libsecret (or GLib) may lack: those are looked up one by
/// one, and a question whose functions are missing is not asked (null).
class SecretServiceChecks {
  SecretServiceChecks._(DynamicLibrary library)
    : _serviceGet = _find(
        () => library.lookupFunction<_ServiceGetC, _ServiceGetDart>(
          'secret_service_get_sync',
        ),
      ),
      _forAlias = _find(
        () => library.lookupFunction<_ForAliasC, _ForAliasDart>(
          'secret_collection_for_alias_sync',
        ),
      ),
      _collectionLocked = _find(
        () => library.lookupFunction<_GetLockedC, _GetLockedDart>(
          'secret_collection_get_locked',
        ),
      ),
      _search = _find(
        () => library.lookupFunction<_SearchC, _SearchDart>(
          'secret_service_search_sync',
        ),
      ),
      _itemLocked = _find(
        () => library.lookupFunction<_GetLockedC, _GetLockedDart>(
          'secret_item_get_locked',
        ),
      ),
      _objectUnref = _find(
        () => library.lookupFunction<_UnrefC, _UnrefDart>('g_object_unref'),
      ),
      _objectUnrefPointer = _find(
        () => library.lookup<NativeFunction<_UnrefC>>('g_object_unref').cast(),
      ),
      _hashTableNew = _find(
        () => library.lookupFunction<_HashTableNewC, _HashTableNewDart>(
          'g_hash_table_new',
        ),
      ),
      _hashTableInsert = _find(
        () => library.lookupFunction<_HashTableInsertC, _HashTableInsertDart>(
          'g_hash_table_insert',
        ),
      ),
      _hashTableUnref = _find(
        () => library.lookupFunction<_UnrefC, _UnrefDart>('g_hash_table_unref'),
      ),
      _strHash = _find(() => library.lookup<Void>('g_str_hash')),
      _strEqual = _find(() => library.lookup<Void>('g_str_equal')),
      _listFreeFull = _find(
        () => library.lookupFunction<_ListFreeFullC, _ListFreeFullDart>(
          'g_list_free_full',
        ),
      ),
      _busGet = _find(
        () => library.lookupFunction<_BusGetC, _BusGetDart>('g_bus_get_sync'),
      ),
      _call = _find(
        () => library.lookupFunction<_CallC, _CallDart>(
          'g_dbus_connection_call_sync',
        ),
      ),
      _variantNewString = _find(
        () => library.lookupFunction<_VariantNewStringC, _VariantNewStringDart>(
          'g_variant_new_string',
        ),
      ),
      _variantNewTuple = _find(
        () => library.lookupFunction<_VariantNewTupleC, _VariantNewTupleDart>(
          'g_variant_new_tuple',
        ),
      ),
      _variantChild = _find(
        () => library.lookupFunction<_VariantChildC, _VariantChildDart>(
          'g_variant_get_child_value',
        ),
      ),
      _variantNChildren = _find(
        () => library.lookupFunction<_VariantNChildrenC, _VariantNChildrenDart>(
          'g_variant_n_children',
        ),
      ),
      _variantGetBoolean = _find(
        () =>
            library.lookupFunction<_VariantGetBooleanC, _VariantGetBooleanDart>(
              'g_variant_get_boolean',
            ),
      ),
      _variantGetString = _find(
        () => library.lookupFunction<_VariantGetStringC, _VariantGetStringDart>(
          'g_variant_get_string',
        ),
      ),
      _variantUnref = _find(
        () => library.lookupFunction<_UnrefC, _UnrefDart>('g_variant_unref'),
      ),
      _variantTypeNew = _find(
        () => library.lookupFunction<_VariantTypeNewC, _VariantTypeNewDart>(
          'g_variant_type_new',
        ),
      ),
      _errorFree = _find(
        () =>
            library.lookupFunction<_ErrorFreeC, _ErrorFreeDart>('g_error_free'),
      ),
      _variantTypeFree = _find(
        () =>
            library.lookupFunction<_UnrefC, _UnrefDart>('g_variant_type_free'),
      );

  /// The functions of [library] (libsecret, and GLib through it) that are
  /// there.
  factory SecretServiceChecks.lookup(DynamicLibrary library) =>
      SecretServiceChecks._(library);

  final _ServiceGetDart? _serviceGet;
  final _ForAliasDart? _forAlias;
  final _GetLockedDart? _collectionLocked;
  final _SearchDart? _search;
  final _GetLockedDart? _itemLocked;
  final _UnrefDart? _objectUnref;
  final _P? _objectUnrefPointer;
  final _HashTableNewDart? _hashTableNew;
  final _HashTableInsertDart? _hashTableInsert;
  final _UnrefDart? _hashTableUnref;
  final _P? _strHash;
  final _P? _strEqual;
  final _ListFreeFullDart? _listFreeFull;
  final _BusGetDart? _busGet;
  final _CallDart? _call;
  final _VariantNewStringDart? _variantNewString;
  final _VariantNewTupleDart? _variantNewTuple;
  final _VariantChildDart? _variantChild;
  final _VariantNChildrenDart? _variantNChildren;
  final _VariantGetBooleanDart? _variantGetBoolean;
  final _VariantGetStringDart? _variantGetString;
  final _UnrefDart? _variantUnref;
  final _VariantTypeNewDart? _variantTypeNew;
  final _UnrefDart? _variantTypeFree;
  final _ErrorFreeDart? _errorFree;

  static T? _find<T>(T Function() lookup) {
    try {
      return lookup();
    } on ArgumentError {
      return null;
    }
  }

  /// The items of [attributes] in every collection, locked or not, searched
  /// without a prompt and without loading secrets; null when this libsecret
  /// cannot search so. A failure of the search is thrown through [check].
  ItemSearch? searchItems(
    Arena arena,
    Map<String, String> attributes,
    GErrorCheck check,
  ) {
    final _ServiceGetDart? serviceGet = _serviceGet;
    final _SearchDart? search = _search;
    final _GetLockedDart? itemLocked = _itemLocked;
    final _UnrefDart? unref = _objectUnref;
    final _P? unrefPointer = _objectUnrefPointer;
    final _HashTableNewDart? hashTableNew = _hashTableNew;
    final _HashTableInsertDart? hashTableInsert = _hashTableInsert;
    final _UnrefDart? hashTableUnref = _hashTableUnref;
    final _P? strHash = _strHash;
    final _P? strEqual = _strEqual;
    final _ListFreeFullDart? listFreeFull = _listFreeFull;
    if (serviceGet == null ||
        search == null ||
        itemLocked == null ||
        unref == null ||
        unrefPointer == null ||
        hashTableNew == null ||
        hashTableInsert == null ||
        hashTableUnref == null ||
        strHash == null ||
        strEqual == null ||
        listFreeFull == null) {
      return null;
    }
    final _P service = _openService(arena, serviceGet, check);
    try {
      final _P table = hashTableNew(strHash, strEqual);
      try {
        attributes.forEach((String name, String value) {
          hashTableInsert(
            table,
            name.toNativeUtf8(allocator: arena).cast(),
            value.toNativeUtf8(allocator: arena).cast(),
          );
        });
        final _Err error = _newError(arena);
        // No schema: a keyring loaded locked from disk does not match the
        // xdg:schema attribute libsecret adds for one (seen with
        // gnome-keyring), but does match the attributes themselves.
        final _P items = search(
          service,
          nullptr,
          table,
          _searchAll,
          nullptr,
          error,
        );
        check(error, 'secret_service_search_sync');
        if (items == nullptr) {
          return ItemSearch.none;
        }
        try {
          for (
            Pointer<_GList> node = items.cast();
            node != nullptr;
            node = node.ref.next
          ) {
            if (itemLocked(node.ref.data) != 0) {
              return ItemSearch.locked;
            }
          }
          return ItemSearch.unlocked;
        } finally {
          listFreeFull(items, unrefPointer);
        }
      } finally {
        hashTableUnref(table);
      }
    } finally {
      unref(service);
    }
  }

  /// Whether the default collection exists and is locked, asked without
  /// loading items or prompting: false when there is no default collection,
  /// null when this libsecret cannot ask. A failure is thrown through
  /// [check].
  bool? defaultCollectionLocked(Arena arena, GErrorCheck check) {
    final _ServiceGetDart? serviceGet = _serviceGet;
    final _ForAliasDart? forAlias = _forAlias;
    final _GetLockedDart? collectionLocked = _collectionLocked;
    final _UnrefDart? unref = _objectUnref;
    if (serviceGet == null ||
        forAlias == null ||
        collectionLocked == null ||
        unref == null) {
      return null;
    }
    final _P service = _openService(arena, serviceGet, check);
    try {
      final _Err error = _newError(arena);
      final _P collection = forAlias(
        service,
        'default'.toNativeUtf8(allocator: arena),
        _flagsNone,
        nullptr,
        error,
      );
      check(error, 'secret_collection_for_alias_sync');
      if (collection == nullptr) {
        return false;
      }
      try {
        return collectionLocked(collection) != 0;
      } finally {
        unref(collection);
      }
    } finally {
      unref(service);
    }
  }

  /// Whether nothing owns [secretServiceName] on the session bus and no
  /// service can be started for it (`NameHasOwner` and
  /// `ListActivatableNames` of the bus daemon). Null when that cannot be
  /// told: a function is missing, or a call to the bus daemon fails.
  bool? secretServiceAbsent() {
    final _BusGetDart? busGet = _busGet;
    final _UnrefDart? unref = _objectUnref;
    if (busGet == null || unref == null || _call == null) {
      return null;
    }
    return using((Arena arena) {
      final _Err error = _newError(arena);
      final _P connection = busGet(_busSession, nullptr, error);
      if (_failed(error) || connection == nullptr) {
        return null;
      }
      try {
        final bool? owned = _nameHasOwner(arena, connection);
        if (owned == null) {
          return null;
        }
        if (owned) {
          return false;
        }
        final bool? activatable = _activatable(arena, connection);
        return activatable == null ? null : !activatable;
      } finally {
        unref(connection);
      }
    });
  }

  bool? _nameHasOwner(Arena arena, _P connection) {
    final _VariantNewStringDart? newString = _variantNewString;
    final _VariantNewTupleDart? newTuple = _variantNewTuple;
    final _VariantGetBooleanDart? getBoolean = _variantGetBoolean;
    if (newString == null || newTuple == null || getBoolean == null) {
      return null;
    }
    final Pointer<_P> children = arena<_P>();
    children.value = newString(
      secretServiceName.toNativeUtf8(allocator: arena),
    );
    final _P parameters = newTuple(children, 1);
    return _callBus(arena, connection, 'NameHasOwner', parameters, '(b)', (
      _P value,
    ) {
      return getBoolean(value) != 0;
    });
  }

  bool? _activatable(Arena arena, _P connection) {
    final _VariantNChildrenDart? nChildren = _variantNChildren;
    final _VariantChildDart? child = _variantChild;
    final _VariantGetStringDart? getString = _variantGetString;
    final _UnrefDart? variantUnref = _variantUnref;
    if (nChildren == null ||
        child == null ||
        getString == null ||
        variantUnref == null) {
      return null;
    }
    return _callBus(
      arena,
      connection,
      'ListActivatableNames',
      nullptr,
      '(as)',
      (_P names) {
        final int count = nChildren(names);
        for (int i = 0; i < count; i++) {
          final _P name = child(names, i);
          try {
            if (getString(name, nullptr).toDartString() == secretServiceName) {
              return true;
            }
          } finally {
            variantUnref(name);
          }
        }
        return false;
      },
    );
  }

  /// Calls [method] of the bus daemon with [parameters] (consumed), checks
  /// the reply against [replyType] and gives its first value to [read].
  /// Null when the call fails.
  bool? _callBus(
    Arena arena,
    _P connection,
    String method,
    _P parameters,
    String replyType,
    bool Function(_P value) read,
  ) {
    final _CallDart? call = _call;
    final _VariantChildDart? child = _variantChild;
    final _UnrefDart? variantUnref = _variantUnref;
    final _VariantTypeNewDart? typeNew = _variantTypeNew;
    final _UnrefDart? typeFree = _variantTypeFree;
    if (call == null ||
        child == null ||
        variantUnref == null ||
        typeNew == null ||
        typeFree == null) {
      return null;
    }
    final _P type = typeNew(replyType.toNativeUtf8(allocator: arena));
    try {
      final _Err error = _newError(arena);
      final _P reply = call(
        connection,
        'org.freedesktop.DBus'.toNativeUtf8(allocator: arena),
        '/org/freedesktop/DBus'.toNativeUtf8(allocator: arena),
        'org.freedesktop.DBus'.toNativeUtf8(allocator: arena),
        method.toNativeUtf8(allocator: arena),
        parameters,
        type,
        0,
        _busTimeout,
        nullptr,
        error,
      );
      if (_failed(error) || reply == nullptr) {
        return null;
      }
      try {
        final _P value = child(reply, 0);
        try {
          return read(value);
        } finally {
          variantUnref(value);
        }
      } finally {
        variantUnref(reply);
      }
    } finally {
      typeFree(type);
    }
  }

  _P _openService(Arena arena, _ServiceGetDart serviceGet, GErrorCheck check) {
    final _Err error = _newError(arena);
    final _P service = serviceGet(_flagsNone, nullptr, error);
    check(error, 'secret_service_get_sync');
    if (service == nullptr) {
      // Not expected without an error; reported, so that a read never
      // answers "no secret" on a question it could not ask.
      throw const SecretStoreError(
        function: 'secret_service_get_sync',
        message: 'no Secret Service and no error',
      );
    }
    return service;
  }

  /// Whether [error] holds a `GError`, which is freed (the bus daemon checks
  /// drop their errors: the question then has no answer).
  bool _failed(_Err error) {
    final Pointer<GError> value = error.value;
    if (value == nullptr) {
      return false;
    }
    _errorFree?.call(value);
    error.value = nullptr;
    return true;
  }

  static _Err _newError(Arena arena) {
    final _Err error = arena<Pointer<GError>>();
    error.value = nullptr;
    return error;
  }
}
