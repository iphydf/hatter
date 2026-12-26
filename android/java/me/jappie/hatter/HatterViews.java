package me.jappie.hatter;

import java.util.function.Consumer;

import static java.nio.charset.StandardCharsets.UTF_8;

/**
 * Makes and changes the views of the current activity. Native code calls these
 * methods on the main thread with the IDs of the nodes.
 */
final class HatterViews {
    // We never use an ID twice. Late events of an old view can't reach a new one.
    private static int lastId;

    private HatterViews() {}

    /** Get the node with this ID, or null if the current activity doesn't have it. */
    static HatterNode node(int id) {
        HatterActivity activity = HatterActivity.current();
        return activity == null ? null : activity.nodes.get(id);
    }

    private static void change(int id, Consumer<HatterNode> change) {
        HatterNode node = node(id);
        if (node != null) {
            change.accept(node);
        }
    }

    /** Make a view, one of UI_NODE_*. Returns the ID of the node, or 0 without an activity. */
    static int create(int type) {
        HatterActivity activity = HatterActivity.current();
        if (activity == null) {
            return 0;
        }
        HatterNode node = new HatterNode(++lastId, HatterNode.makeView(activity, type));
        activity.nodes.put(node.id, node);
        return node.id;
    }

    static void setText(int id, int prop, byte[] value) {
        change(id, node -> node.setText(prop, new String(value, UTF_8)));
    }

    static void setNumber(int id, int prop, double value) {
        change(id, node -> node.setNumber(prop, value));
    }

    static void setImageData(int id, byte[] data) {
        change(id, node -> node.setImageData(data));
    }

    static void setHandler(int id, int event, int callback) {
        change(id, node -> node.setHandler(event, callback));
    }

    static void add(int parent, int child, int index) {
        change(parent, node -> change(child, added -> node.add(added, index)));
    }

    static void remove(int parent, int child) {
        change(parent, node -> change(child, node::remove));
    }

    static void destroy(int id) {
        change(id, node -> {
            node.destroy();
            HatterActivity.current().nodes.remove(id);
        });
    }

    static void setRoot(int id) {
        change(id, node -> HatterActivity.current().setContentView(node.view));
    }

    static void clear() {
        HatterActivity activity = HatterActivity.current();
        if (activity != null) {
            activity.nodes.clear();
        }
    }

    /** Run a callback of Haskell and render again. */
    static native void onEvent(int callback);

    static native void onTextChange(int callback, byte[] text);
}
