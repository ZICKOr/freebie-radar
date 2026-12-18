package top.zichuanlan.radar

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** 冷启动通知点击队列：顺序、不丢条目、空队列回 null（Dart 侧靠这一点停止循环）。 */
class PendingItemQueueTest {
    @Test
    fun `连点两条按点击顺序取出，取空后返回 null`() {
        val queue = PendingItemQueue()
        queue.add(101)
        queue.add(202)

        assertEquals(listOf(101, 202), queue.snapshot())
        assertEquals(101, queue.take())
        assertEquals(202, queue.take())
        assertNull(queue.take())
    }

    @Test
    fun `注册前到达的条目注册后仍能取到`() {
        val queue = PendingItemQueue()
        // 「注册前」：Flutter 还没 setMethodCallHandler，点击只能先入队
        queue.add(303)
        // 注册后 Dart 第一次 take 就拿到，而不是因为被后来的点击覆盖而丢失
        assertEquals(303, queue.take())
        assertNull(queue.take())
    }

    @Test
    fun `非正数 id 不入队`() {
        val queue = PendingItemQueue()
        queue.add(0)
        queue.add(-1)
        assertNull(queue.take())
    }
}
