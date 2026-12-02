import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:secure_flow_store/src/linux/check_rules.dart';
import 'package:secure_flow_store/src/linux/libsecret_bindings.dart';
import 'package:secure_flow_store/src/secret_store.dart';

/// `SECRET_SERVICE_NONE`, `SECRET_COLLECTION_NONE`: open without loading
/// collections or items, and without asking to unlock anything.
const int _flagsNone = 0;

/// `SECRET_SEARCH_ALL` without `SECRET_SEARCH_UNLOCK` or
/// `SECRET_SEARCH_LOAD_SECRETS`: every matching item, locked ones too,
/// without a prompt.
const int _searchAll = 1 << 1;

typedef _P = Pointer<Void>;
typedef _Err = Pointer<Pointer<GError>>;
typedef _Str = Pointer<Utf8>;

typedef _ServiceGetTypeC = UintPtr Function();
typedef _ServiceGetTypeDart = int Function();
typedef _ServiceOpenC = _P Function(UintPtr, _Str, Int32, _P, _Err);
typedef _ServiceOpenDart = _P Function(int, _Str, int, _P, _Err);
typedef _ForAliasC = _P Function(_P, _Str, Int32, _P, _Err);
typedef _ForAliasDart = _P Function(_P, _Str, int, _P, _Err);
typedef _GetLockedC = Int32 Function(_P);
typedef _GetLockedDart = int Function(_P);
typedef _SearchC = _P Function(_P, Pointer<SecretSchema>, _P, Int32, _P, _Err);
typedef _SearchDart = _P Function(_P, Pointer<SecretSchema>, _P, int, _P, _Err);
typedef _UnrefC = Void Function(_P);
typedef _UnrefDart = void Function(_P);
typedef _HashTableNew = _P Function(_P, _P);
typedef _HashTableInsertC = Int32 Function(_P, _P, _P);
typedef _HashTableInsertDart = int Function(_P, _P, _P);
typedef _ListFreeFullC = Void Function(_P, _P);
typedef _ListFreeFullDart = void Function(_P, _P);
typedef _LoadCollectionsC = Int32 Function(_P, _P, _Err);
typedef _LoadCollectionsDart = int Function(_P, _P, _Err);
typedef _GetCollectionsC = _P Function(_P);
typedef _CachedPropertyC = _P Function(_P, _Str);
typedef _VariantChildrenC = Size Function(_P);
typedef _VariantChildrenDart = int Function(_P);

/// `GList`.
// Used only as a type argument (Pointer<_GList>), which the Dart 3.8 analyzer
// does not count as a reference.
// ignore: unused_element
final class _GList extends Struct {
  external _P data;
  external Pointer<_GList> next;
  external Pointer<_GList> prev;
}

/// Throws the `GError` in an error slot, if any, as a [SecretStoreError]
/// naming the function, and frees it.
typedef GErrorCheck =
    void Function(Pointer<Pointer<GError>> error, String function);

/// The questions of [deleteVerified] and [checkEmptyRead], asked of a
/// `SecretService` of its own for each question.
///
/// The shared one (`secret_service_get_sync`) is not used: when other code of
/// the process has loaded its collections, libsecret answers from their
/// cached properties, which are stale without a running main loop. A new one
/// has nothing cached, so every answer comes from the Secret Service.
class LibsecretChecks implements SecretServiceQuestions {
  LibsecretChecks._(DynamicLibrary library, this._check)
    : _serviceGetType = library
          .lookupFunction<_ServiceGetTypeC, _ServiceGetTypeDart>(
            'secret_service_get_type',
          ),
      _serviceOpen = library.lookupFunction<_ServiceOpenC, _ServiceOpenDart>(
        'secret_service_open_sync',
      ),
      _forAlias = library.lookupFunction<_ForAliasC, _ForAliasDart>(
        'secret_collection_for_alias_sync',
      ),
      _collectionLocked = library.lookupFunction<_GetLockedC, _GetLockedDart>(
        'secret_collection_get_locked',
      ),
      _search = library.lookupFunction<_SearchC, _SearchDart>(
        'secret_service_search_sync',
      ),
      _itemLocked = library.lookupFunction<_GetLockedC, _GetLockedDart>(
        'secret_item_get_locked',
      ),
      _objectUnref = library.lookupFunction<_UnrefC, _UnrefDart>(
        'g_object_unref',
      ),
      _objectUnrefPointer = library
          .lookup<NativeFunction<_UnrefC>>('g_object_unref')
          .cast(),
      _hashTableNew = library.lookupFunction<_HashTableNew, _HashTableNew>(
        'g_hash_table_new',
      ),
      _hashTableInsert = library
          .lookupFunction<_HashTableInsertC, _HashTableInsertDart>(
            'g_hash_table_insert',
          ),
      _hashTableUnref = library.lookupFunction<_UnrefC, _UnrefDart>(
        'g_hash_table_unref',
      ),
      _strHash = library.lookup<Void>('g_str_hash'),
      _strEqual = library.lookup<Void>('g_str_equal'),
      _listFreeFull = library.lookupFunction<_ListFreeFullC, _ListFreeFullDart>(
        'g_list_free_full',
      ),
      _loadCollections = library
          .lookupFunction<_LoadCollectionsC, _LoadCollectionsDart>(
            'secret_service_load_collections_sync',
          ),
      _getCollections = library
          .lookupFunction<_GetCollectionsC, _GetCollectionsC>(
            'secret_service_get_collections',
          ),
      _cachedProperty = library
          .lookupFunction<_CachedPropertyC, _CachedPropertyC>(
            'g_dbus_proxy_get_cached_property',
          ),
      _variantChildren = library
          .lookupFunction<_VariantChildrenC, _VariantChildrenDart>(
            'g_variant_n_children',
          ),
      _variantUnref = library.lookupFunction<_UnrefC, _UnrefDart>(
        'g_variant_unref',
      );

  /// The checks on [library] (libsecret, and GLib through it), or null when
  /// it lacks one of their functions.
  static LibsecretChecks? load(DynamicLibrary library, GErrorCheck check) {
    try {
      return LibsecretChecks._(library, check);
    } on ArgumentError {
      return null;
    }
  }

  final GErrorCheck _check;
  final _ServiceGetTypeDart _serviceGetType;
  final _ServiceOpenDart _serviceOpen;
  final _ForAliasDart _forAlias;
  final _GetLockedDart _collectionLocked;
  final _SearchDart _search;
  final _GetLockedDart _itemLocked;
  final _UnrefDart _objectUnref;
  final _P _objectUnrefPointer;
  final _HashTableNew _hashTableNew;
  final _HashTableInsertDart _hashTableInsert;
  final _UnrefDart _hashTableUnref;
  final _P _strHash;
  final _P _strEqual;
  final _ListFreeFullDart _listFreeFull;
  final _LoadCollectionsDart _loadCollections;
  final _GetCollectionsC _getCollections;
  final _CachedPropertyC _cachedProperty;
  final _VariantChildrenDart _variantChildren;
  final _UnrefDart _variantUnref;

  /// The state of the default collection, asked without loading its items or
  /// prompting.
  @override
  DefaultCollection defaultCollection() => _withService((_P service, Arena a) {
    final _Err error = _newError(a);
    final _P collection = _forAlias(
      service,
      'default'.toNativeUtf8(allocator: a),
      _flagsNone,
      nullptr,
      error,
    );
    _check(error, 'secret_collection_for_alias_sync');
    if (collection == nullptr) {
      return DefaultCollection.missing;
    }
    try {
      return _collectionLocked(collection) != 0
          ? DefaultCollection.locked
          : DefaultCollection.unlocked;
    } finally {
      _objectUnref(collection);
    }
  });

  /// The items with [attributes] in every collection, searched without
  /// unlocking anything or loading secrets.
  ///
  /// No schema is passed, and `xdg:schema` must not be in [attributes]:
  /// gnome-keyring does not find a locked item by it. An item of another
  /// schema with the same attributes is found too, and counts.
  @override
  ItemSearch search(Map<String, String> attributes) =>
      _withService((_P service, Arena a) {
        final _P table = _hashTableNew(_strHash, _strEqual);
        try {
          attributes.forEach((String name, String value) {
            _hashTableInsert(
              table,
              name.toNativeUtf8(allocator: a).cast(),
              value.toNativeUtf8(allocator: a).cast(),
            );
          });
          final _Err error = _newError(a);
          final _P items = _search(
            service,
            nullptr,
            table,
            _searchAll,
            nullptr,
            error,
          );
          _check(error, 'secret_service_search_sync');
          return _stateOf(items);
        } finally {
          _hashTableUnref(table);
        }
      });

  /// Whether a collection of the service is locked and its `Items` property
  /// is empty or cannot be read, asked without loading items or prompting.
  ///
  /// gnome-keyring and KWallet list the items of a locked collection;
  /// KeePassXC lists none, and its search skips locked databases, so an item
  /// there would not be found. An empty locked collection of gnome-keyring
  /// counts too (a needless failure, which unlocking it ends). A service
  /// whose collections cannot be listed has its answer thrown.
  @override
  bool lockedCollectionHidesItems() => _withService((_P service, Arena a) {
    final _Err error = _newError(a);
    _loadCollections(service, nullptr, error);
    _check(error, 'secret_service_load_collections_sync');
    final _P collections = _getCollections(service);
    if (collections == nullptr) {
      // Loaded, yet none: a Secret Service has at least its session
      // collection, so this is not taken for "none is locked".
      throw const SecretStoreError(
        function: 'secret_service_get_collections',
        message: 'the Secret Service listed no collections',
      );
    }
    try {
      for (
        Pointer<_GList> node = collections.cast();
        node != nullptr;
        node = node.ref.next
      ) {
        final _P collection = node.ref.data;
        if (_collectionLocked(collection) == 0) {
          continue;
        }
        final _P items = _cachedProperty(
          collection,
          'Items'.toNativeUtf8(allocator: a),
        );
        if (items == nullptr) {
          return true;
        }
        try {
          if (_variantChildren(items) == 0) {
            return true;
          }
        } finally {
          _variantUnref(items);
        }
      }
      return false;
    } finally {
      _listFreeFull(collections, _objectUnrefPointer);
    }
  });

  /// The state of [items], a `GList` of `SecretItem`, which is freed.
  ItemSearch _stateOf(_P items) {
    if (items == nullptr) {
      return ItemSearch.none;
    }
    try {
      for (
        Pointer<_GList> node = items.cast();
        node != nullptr;
        node = node.ref.next
      ) {
        if (_itemLocked(node.ref.data) != 0) {
          return ItemSearch.locked;
        }
      }
      return ItemSearch.unlocked;
    } finally {
      _listFreeFull(items, _objectUnrefPointer);
    }
  }

  T _withService<T>(T Function(_P service, Arena arena) question) =>
      using((Arena arena) {
        final _Err error = _newError(arena);
        final _P service = _serviceOpen(
          _serviceGetType(),
          nullptr,
          _flagsNone,
          nullptr,
          error,
        );
        _check(error, 'secret_service_open_sync');
        if (service == nullptr) {
          throw const SecretStoreError(
            function: 'secret_service_open_sync',
            message: 'no Secret Service and no error',
          );
        }
        try {
          return question(service, arena);
        } finally {
          _objectUnref(service);
        }
      });

  static _Err _newError(Arena arena) {
    final _Err error = arena<Pointer<GError>>();
    error.value = nullptr;
    return error;
  }
}
