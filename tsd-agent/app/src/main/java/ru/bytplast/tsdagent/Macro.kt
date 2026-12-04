package ru.bytplast.tsdagent

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.PixelFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Display
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class MacroPlayer(private val context: android.content.Context, private val config: AgentConfig) {
    fun run(message: JSONObject): JSONObject {
        val jobId = message.optString("jobId")
        val blockId = message.optString("blockId")
        val deviceType = message.optString("deviceType")
        if (deviceType.isNotEmpty() && deviceType != Identity.deviceType())
            return result(jobId, false, "device type mismatch", null)
        val service = AgentAccessibility.instance
            ?: return result(jobId, false, "accessibility not enabled", null)
        val steps = message.optJSONArray("steps") ?: return result(jobId, false, "нет шагов", null)
        for (index in 0 until steps.length()) {
            val step = steps.getJSONObject(index)
            val error = try {
                when (step.optString("op")) {
                    "launch" -> launch(step.optString("package"))
                    "wait" -> waitFor(service, step)
                    "tap" -> if (service.tap(step.optString("text"), step.optDouble("x", 0.5).toFloat(), step.optDouble("y", 0.5).toFloat())) null else "tap miss"
                    "swipe" -> if (service.swipe(step)) null else "swipe miss"
                    "text" -> if (service.typeText(step.optString("value"))) null else "нет поля ввода"
                    "key" -> if (service.key(step.optString("code"))) null else "клавиша"
                    "pause" -> { Thread.sleep(step.optLong("ms", step.optLong("timeoutMs", 500))); null }
                    else -> "неизвестный шаг"
                }
            } catch (ex: Exception) {
                ex.message ?: "шаг"
            }
            if (error != null)
                return result(jobId, false, error, index)
        }
        if (message.optBoolean("once") && blockId.isNotEmpty())
            config.rememberBlock(blockId)
        return result(jobId, true, "", null)
    }

    private fun launch(packageName: String): String? {
        val intent = context.packageManager.getLaunchIntentForPackage(packageName)
            ?: return "приложение не установлено"
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
        return null
    }

    private fun waitFor(service: AgentAccessibility, step: JSONObject): String? {
        val text = step.optString("text")
        val timeout = step.optLong("timeoutMs", 10000)
        val until = System.currentTimeMillis() + timeout
        while (System.currentTimeMillis() < until) {
            if (text.isNotEmpty() && service.hasText(text)) return null
            Thread.sleep(300)
        }
        return "wait timeout"
    }

    private fun result(jobId: String, ok: Boolean, error: String, step: Int?): JSONObject {
        val json = JSONObject().put("type", "jobResult").put("jobId", jobId).put("ok", ok).put("error", error)
        if (step != null) json.put("failedStep", step)
        return json
    }
}

class AgentAccessibility : AccessibilityService() {
    override fun onServiceConnected() {
        instance = this
        Thread {
            try {
                Thread.sleep(400)
            } catch (_: InterruptedException) {
                return@Thread
            }
            if (Build.VERSION.SDK_INT >= 30) {
                val bitmap = frame(320)
                AgentTrace.note(
                    "screen",
                    if (bitmap != null) "пробный снимок ${bitmap.width}x${bitmap.height} без запроса" else "пробный снимок не вышел"
                )
                bitmap?.recycle()
            } else {
                ScreenStreamer.probe(this)
            }
        }.start()
    }
    override fun onDestroy() { if (instance == this) instance = null }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}
    override fun onInterrupt() {}

    fun hasText(text: String): Boolean = onMain { rootInActiveWindow?.findAccessibilityNodeInfosByText(text)?.isNotEmpty() == true }

    fun cover(show: Boolean) {
        val apply = {
            val manager = getSystemService(WINDOW_SERVICE) as WindowManager
            val current = coverView
            if (!show) {
                if (current != null) {
                    try {
                        manager.removeView(current)
                    } catch (_: Exception) {
                    }
                    coverView = null
                }
            } else if (current == null) {
                val view = View(this)
                view.setBackgroundColor(0xFF111111.toInt())
                view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                val params = WindowManager.LayoutParams(
                    WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.OPAQUE
                )
                params.gravity = Gravity.START or Gravity.TOP
                try {
                    manager.addView(view, params)
                    coverView = view
                } catch (ex: Exception) {
                    AgentTrace.note("screen", "шторка запроса не встала: " + (ex.message ?: ex.javaClass.simpleName))
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) apply() else Handler(Looper.getMainLooper()).post(apply)
    }

    fun acceptCaptureDialog(): Boolean {
        val click = onMain { captureButton() } ?: return false
        if (click.clicked) return true
        return tapPixels(click.x, click.y)
    }

    private fun captureButton(): CaptureClick? {
        val roots = ArrayList<AccessibilityNodeInfo>()
        rootInActiveWindow?.let { roots.add(it) }
        windows?.forEach { window -> window.root?.let { roots.add(it) } }
        for (root in roots) {
            if (root.packageName?.toString() != "com.android.systemui") continue
            val marked = root.findAccessibilityNodeInfosByViewId("com.android.systemui:id/dialog_title").orEmpty() +
                root.findAccessibilityNodeInfosByViewId("com.android.systemui:id/dialog_icon").orEmpty()
            if (marked.isEmpty()) continue
            val button = root.findAccessibilityNodeInfosByViewId("android:id/button1")?.firstOrNull() ?: continue
            if (button.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return CaptureClick(true, 0, 0)
            val bounds = android.graphics.Rect()
            button.getBoundsInScreen(bounds)
            if (bounds.width() > 0 && bounds.height() > 0) return CaptureClick(false, bounds.centerX(), bounds.centerY())
        }
        return null
    }

    private fun tapPixels(x: Int, y: Int): Boolean {
        val size = realScreen()
        if (size.first <= 0 || size.second <= 0) return false
        return gesture(x.toFloat() / size.first, y.toFloat() / size.second, x.toFloat() / size.first, y.toFloat() / size.second)
    }

    fun tap(text: String, x: Float, y: Float): Boolean {
        if (text.isNotEmpty()) {
            val clicked = onMain {
                val nodes = rootInActiveWindow?.findAccessibilityNodeInfosByText(text).orEmpty()
                val node = nodes.firstOrNull { it.isVisibleToUser }
                node?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true ||
                    node?.parent?.performAction(AccessibilityNodeInfo.ACTION_CLICK) == true
            }
            if (clicked) return true
        }
        return gesture(x, y, x, y)
    }

    fun swipe(step: JSONObject): Boolean =
        gesture(step.optDouble("x1", 0.5).toFloat(), step.optDouble("y1", 0.8).toFloat(), step.optDouble("x2", 0.5).toFloat(), step.optDouble("y2", 0.2).toFloat())

    fun typeText(value: String): Boolean = onMain {
        val root = rootInActiveWindow ?: return@onMain false
        val focused = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        val target = focused ?: findEditable(root)
        if (target == null) return@onMain false
        val args = Bundle()
        args.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, value)
        target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    fun frame(maxWidth: Int): Bitmap? {
        if (Build.VERSION.SDK_INT < 30) return null
        val latch = CountDownLatch(1)
        val box = arrayOfNulls<Bitmap>(1)
        try {
            takeScreenshot(Display.DEFAULT_DISPLAY, mainExecutor, object : TakeScreenshotCallback {
                override fun onSuccess(result: ScreenshotResult) {
                    try {
                        lastShotError = 0
                        val hardware = result.hardwareBuffer
                        val wrapped = Bitmap.wrapHardwareBuffer(hardware, result.colorSpace)
                        hardware.close()
                        if (wrapped != null) box[0] = software(wrapped, maxWidth)
                    } catch (_: Exception) {
                    } finally {
                        latch.countDown()
                    }
                }

                override fun onFailure(errorCode: Int) {
                    lastShotError = errorCode
                    if (errorCode == 3) {
                        if (!intervalNoted) {
                            intervalNoted = true
                            AgentTrace.note("screen", "снимок специальных возможностей слишком частый")
                        }
                    } else {
                        AgentTrace.note("screen", "снимок специальных возможностей отклонён: $errorCode")
                    }
                    latch.countDown()
                }
            })
        } catch (ex: Exception) {
            AgentTrace.note("screen", "снимок специальных возможностей: " + (ex.message ?: ex.javaClass.simpleName))
            return null
        }
        latch.await(1500, TimeUnit.MILLISECONDS)
        return box[0]
    }

    private fun software(source: Bitmap, maxWidth: Int): Bitmap {
        val soft = if (source.config == Bitmap.Config.HARDWARE) {
            val copy = source.copy(Bitmap.Config.ARGB_8888, false)
            source.recycle()
            copy ?: source
        } else source
        if (maxWidth <= 0 || soft.width <= maxWidth) return soft
        val height = (soft.height * (maxWidth.toFloat() / soft.width)).toInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(soft, maxWidth, height, true)
        if (scaled !== soft) soft.recycle()
        return scaled
    }

    fun key(code: String): Boolean = when (code) {
        "back" -> onMain { performGlobalAction(GLOBAL_ACTION_BACK) }
        "home" -> onMain { performGlobalAction(GLOBAL_ACTION_HOME) }
        "recents" -> onMain { performGlobalAction(GLOBAL_ACTION_RECENTS) }
        "enter" -> onMain {
            val node = rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            node?.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id) == true
        }
        else -> false
    }

    private fun findEditable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isEditable) return node
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = findEditable(child)
            if (found != null) return found
        }
        return null
    }

    private fun realScreen(): Pair<Int, Int> {
        val metrics = android.util.DisplayMetrics()
        val display = getSystemService(android.hardware.display.DisplayManager::class.java)
            ?.getDisplay(android.view.Display.DEFAULT_DISPLAY)
        @Suppress("DEPRECATION")
        display?.getRealMetrics(metrics)
        if (metrics.widthPixels > 0 && metrics.heightPixels > 0)
            return metrics.widthPixels to metrics.heightPixels
        val fallback = resources.displayMetrics
        return fallback.widthPixels to fallback.heightPixels
    }

    private fun gesture(x1: Float, y1: Float, x2: Float, y2: Float): Boolean {
        val size = realScreen()
        val path = Path()
        val startX = x1 * size.first
        val startY = y1 * size.second
        var endX = x2 * size.first
        var endY = y2 * size.second
        if (startX == endX && startY == endY) endX += 1f
        path.moveTo(startX, startY)
        path.lineTo(endX, endY)
        val stroke = GestureDescription.StrokeDescription(path, 0, if (x1 == x2 && y1 == y2) 50 else 300)
        val gesture = GestureDescription.Builder().addStroke(stroke).build()
        val latch = CountDownLatch(1)
        var ok = false
        dispatchGesture(gesture, object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) { ok = true; latch.countDown() }
            override fun onCancelled(gestureDescription: GestureDescription?) { latch.countDown() }
        }, null)
        latch.await(2, TimeUnit.SECONDS)
        return ok
    }

    private fun <T> onMain(block: () -> T): T {
        if (Looper.myLooper() == Looper.getMainLooper()) return block()
        val latch = CountDownLatch(1)
        val box = arrayOfNulls<Any>(1)
        var thrown: Throwable? = null
        Handler(Looper.getMainLooper()).post {
            try { box[0] = block() } catch (error: Throwable) { thrown = error }
            latch.countDown()
        }
        latch.await(5, TimeUnit.SECONDS)
        thrown?.let { throw it }
        @Suppress("UNCHECKED_CAST")
        return box[0] as T
    }

    companion object {
        @Volatile var instance: AgentAccessibility? = null
        @Volatile var lastShotError: Int = 0
        private var intervalNoted = false
        private var coverView: View? = null
        fun connected() = instance != null
    }
}

private class CaptureClick(val clicked: Boolean, val x: Int, val y: Int)
