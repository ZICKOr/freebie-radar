package top.zichuanlan.radar

/**
 * 冷启动前点开的通知条目：按点击顺序排队。
 *
 * 进程刚起来、Flutter 还没注册 MethodChannel 时，通知点击只能先存下来。
 * 存单值会让「先后点两条」只打开后一条（前一条被覆盖），所以这里用队列：
 * Dart 侧启动时循环取到 null 为止，按点击顺序逐个打开。
 */
class PendingItemQueue {
    private val items = ArrayDeque<Int>()

    /** 入队；非正数 id 直接忽略（通知不会给出这种值，但别让脏数据占位）。 */
    fun add(itemId: Int) {
        if (itemId > 0) items.addLast(itemId)
    }

    /** 取队首；队列空返回 null（Dart 侧以此为「取完」）。 */
    fun take(): Int? = if (items.isEmpty()) null else items.removeFirst()

    /** 只读快照，测试与排障用。 */
    fun snapshot(): List<Int> = items.toList()
}
