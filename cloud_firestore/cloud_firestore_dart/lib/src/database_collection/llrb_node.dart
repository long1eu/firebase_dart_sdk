// File created by
// Lung Razvan <long1eu>
// on 19/09/2018

// ignore: one_member_abstracts
/// Visits the entries of a tree in order and decides after each one whether to go on.
abstract class ShortCircuitingNodeVisitor<K, V> {
  /// Called with the next entry; returns false to stop the traversal.
  bool shouldContinue(K key, V value);
}

/// A [ShortCircuitingNodeVisitor] that never stops: it visits every entry.
abstract class NodeVisitor<K, V> implements ShortCircuitingNodeVisitor<K, V> {
  @override
  bool shouldContinue(K key, V value) {
    visitEntry(key, value);
    return true;
  }

  /// Called with each entry, in order.
  void visitEntry(K key, V value);
}

/// The color of a node of a red-black tree.
enum LLRBNodeColor {
  /// A node that may not have a red child.
  red,

  /// A node that counts towards the black height of the tree.
  black,
}

/// A node of a left-leaning red-black tree, the structure behind `RBTreeSortedMap`. Nodes are
/// immutable: operations return a new node and share the unchanged subtrees. An empty subtree is an
/// `LLRBEmptyNode`. Mirrors the Android SDK's `LLRBNode`.
abstract class LLRBNode<K, V> {
  /// Base constructor; the nodes are immutable, so it is const.
  const LLRBNode();

  /// Returns a node with the given parts, each falling back to the current one when null. The result has the given
  /// [color]. The empty node has nothing to copy: it ignores the arguments and returns itself.
  LLRBNode<K, V> copy(
    K? key,
    V? value,
    LLRBNodeColor color,
    LLRBNode<K, V>? left,
    LLRBNode<K, V>? right,
  );

  /// Returns the tree with [key] set to [value], using [comparator] to find its place; an equal key
  /// is replaced.
  LLRBNode<K, V> insert(K key, V value, Comparator<K> comparator);

  /// Returns the tree without [key]. The nodes on the path to the key are rebuilt even when the key is absent, so
  /// callers check that the key is present first, as `RBTreeSortedMap.remove` does.
  LLRBNode<K, V> remove(K key, Comparator<K> comparator);

  /// Whether this is an empty subtree, which has no key, value or children.
  bool get isEmpty;

  /// Whether this node is red; empty nodes are not.
  bool get isRed;

  /// The key of this node, or null for an empty node.
  K? get key;

  /// The value of this node, or null for an empty node.
  V? get value;

  /// The subtree of keys smaller than [key]; the empty node for a leaf.
  LLRBNode<K, V> get left;

  /// The subtree of keys greater than [key]; the empty node for a leaf.
  LLRBNode<K, V> get right;

  /// The node with the smallest key in this subtree.
  LLRBNode<K, V> get min;

  /// The node with the largest key in this subtree.
  LLRBNode<K, V> get max;

  /// The number of entries in this subtree.
  int get length;

  /// Calls [visitor] for every entry, from the smallest key to the largest.
  void inOrderTraversal(NodeVisitor<K, V> visitor);

  /// Visits the entries in ascending key order until [visitor] returns false. Returns false when it
  /// was stopped, true when every entry was visited.
  bool shortCircuitingInOrderTraversal(
    ShortCircuitingNodeVisitor<K, V> visitor,
  );

  /// Visits the entries in descending key order until [visitor] returns false. Returns false when
  /// it was stopped, true when every entry was visited.
  bool shortCircuitingReverseOrderTraversal(
    ShortCircuitingNodeVisitor<K, V> visitor,
  );
}
