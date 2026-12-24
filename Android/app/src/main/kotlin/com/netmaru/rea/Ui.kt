package com.netmaru.rea

import android.content.Context
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView

const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
const val WRAP = ViewGroup.LayoutParams.WRAP_CONTENT

/** The app's look (docs/design/app-mockup.html): cream paper, dark green, an orange selected tab;
 *  at night the intro's dark green with the cream as ink. Plain views built in code, as the app has
 *  no layouts or AndroidX. */
class Ui(val context: Context) {
    val night = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    private fun pick(light: Long, dark: Long) = (if (night) dark else light).toInt()
    val paper = pick(0xFFF6F3EA, 0xFF16211D)
    val card = pick(0xFFFFFDF6, 0xFF22312B)
    val ink = pick(0xFF16211D, 0xFFF6F3EA)
    val line = pick(0xFFE4DFD0, 0xFF3A4B43)
    /** Buttons, with [onGreen] text. */
    val green = pick(0xFF1F4A3D, 0xFF9FD3BA)
    val onGreen = pick(0xFFFFFFFF, 0xFF16211D)
    val mint = pick(0xFFDCEBD2, 0xFF2F463B)
    val dim = pick(0xFF7B8079, 0xFF9DB3A8)
    val orange = 0xFFE8672C.toInt()

    private val density = context.resources.displayMetrics.density
    fun dp(v: Number) = Math.round(v.toFloat() * density)

    fun round(fill: Int, radius: Number, stroke: Int? = null, width: Number = 1) = GradientDrawable().apply {
        setColor(fill); cornerRadius = dp(radius).toFloat()
        if (stroke != null) setStroke(dp(width), stroke)
    }

    fun text(s: CharSequence, size: Float = 15f, color: Int = ink, bold: Boolean = false) = TextView(context).apply {
        text = s; textSize = size; setTextColor(color)
        if (bold) typeface = Typeface.DEFAULT_BOLD
    }

    fun hint(s: CharSequence) = text(s, 13f, dim).apply { setLineSpacing(0f, 1.25f) }
    fun mono(s: CharSequence, size: Float = 15f, color: Int = ink) = text(s, size, color).apply { typeface = Typeface.MONOSPACE }
    fun title(s: CharSequence) = text(s, 28f, bold = true)
    /** A group's small heading above its card. */
    fun section(s: CharSequence) = hint(s).apply { setPadding(dp(4), dp(18), 0, 0) }

    fun column(build: LinearLayout.() -> Unit = {}) = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; build() }
    fun row(build: LinearLayout.() -> Unit = {}) = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL; build() }

    fun card(build: LinearLayout.() -> Unit) = column {
        background = round(card, 16, line)
        setPadding(dp(16), dp(14), dp(16), dp(14))
        layoutParams = LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(12) }
        build()
    }

    fun button(label: String, primary: Boolean = true, onClick: () -> Unit) = text(label, 15f, if (primary) onGreen else ink, bold = true).apply {
        gravity = Gravity.CENTER
        background = if (primary) round(green, 14) else round(0, 14, line, 1.5f)
        setPadding(dp(12), dp(13), dp(12), dp(13))
        layoutParams = LinearLayout.LayoutParams(MATCH, WRAP).apply { topMargin = dp(10) }
        setOnClickListener { onClick() }
    }

    /** [on]: the filter in use (ink); [soft]: an example to tap (mint); [icon]: a [LineIcon] before the label. */
    fun chip(label: String, on: Boolean = false, soft: Boolean = false, icon: Int? = null, onClick: () -> Unit) =
        text(label, 14f, if (on) paper else ink).apply {
            if (icon != null) {
                setCompoundDrawablesRelative(LineIcon(icon, currentTextColor).apply { setBounds(0, 0, dp(15), dp(15)) }, null, null, null)
                compoundDrawablePadding = dp(5)
            }
            background = when { on -> round(ink, 20); soft -> round(mint, 20); else -> round(card, 20, line) }
            setPadding(dp(14), dp(7), dp(14), dp(7))
            layoutParams = LinearLayout.LayoutParams(WRAP, WRAP).apply { marginEnd = dp(8) }
            setOnClickListener { onClick() }
        }

    fun field(hint: String = "", size: Float = 16f) = EditText(context).apply {
        this.hint = hint; textSize = size
        setTextColor(ink); setHintTextColor(dim)
        backgroundTintList = ColorStateList.valueOf(green)
    }

    fun toggle(label: String, on: Boolean, change: (Boolean) -> Unit) = Switch(context).apply {
        text = label; textSize = 15f; setTextColor(ink)
        setPadding(0, dp(10), 0, dp(10))
        isChecked = on
        setOnCheckedChangeListener { _, value -> change(value) }
    }

    fun divider() = View(context).apply { setBackgroundColor(line); layoutParams = LinearLayout.LayoutParams(MATCH, dp(1)) }

    /** A screen: its content scrolling, clear of the floating tab bar; [pinned] stays above it. */
    fun page(pinned: View? = null, build: LinearLayout.() -> Unit): View {
        val scroll = ScrollView(context).apply {
            clipToPadding = false
            isFillViewport = true
            addView(column { setPadding(dp(20), dp(if (pinned == null) 20 else 4), dp(20), dp(96)); build() })
        }
        if (pinned == null) return scroll
        return column {
            addView(pinned.apply { setPadding(dp(20), dp(20), dp(20), 0) })
            addView(scroll, LinearLayout.LayoutParams(MATCH, 0, 1f))
        }
    }
}

fun LinearLayout.add(view: View, weight: Float): View { addView(view, LinearLayout.LayoutParams(0, WRAP, weight)); return view }

/** The pencil beside a word added by hand ([LineIcon]; ✎ itself comes out of the emoji font as a picture). */
const val PENCIL = 4

/** The tab bar's icons and the pencil, drawn as lines on a 24-unit square (no icon font, no image files). */
class LineIcon(private val icon: Int, color: Int) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND; this.color = color
    }

    override fun draw(canvas: Canvas) {
        val u = bounds.width() / 24f
        canvas.save()
        canvas.translate(bounds.left.toFloat(), bounds.top.toFloat())
        paint.strokeWidth = 1.8f * u
        fun line(vararg p: Float) { for (i in 0 until p.size - 3 step 2) canvas.drawLine(p[i] * u, p[i + 1] * u, p[i + 2] * u, p[i + 3] * u, paint) }
        fun box(l: Float, t: Float, r: Float, b: Float) = canvas.drawRoundRect(l * u, t * u, r * u, b * u, 2.5f * u, 2.5f * u, paint)
        when (icon) {
            HOME -> { line(3.5f, 11.5f, 12f, 4f, 20.5f, 11.5f); line(6f, 10f, 6f, 20f, 18f, 20f, 18f, 10f) }
            WORDS -> { box(5f, 3.5f, 19f, 20.5f); line(9f, 8.5f, 15f, 8.5f); line(9f, 12.5f, 15f, 12.5f) }
            PRACTICE -> {
                box(2.5f, 6f, 21.5f, 18f)
                for (x in listOf(6.5f, 10.2f, 13.8f, 17.5f)) canvas.drawPoint(x * u, 10f * u, paint)
                line(8.5f, 14.5f, 15.5f, 14.5f)
            }
            PENCIL -> { line(4.5f, 19.5f, 6f, 14.5f, 15.5f, 5f, 19f, 8.5f, 9.5f, 18f, 4.5f, 19.5f); line(13f, 7.5f, 16.5f, 11f) }
            else -> { // three sliders
                for ((y, knob) in listOf(6.5f to 15f, 12f to 8.5f, 17.5f to 14f)) {
                    line(4f, y, 20f, y)
                    canvas.drawCircle(knob * u, y * u, 2.1f * u, paint.apply { style = Paint.Style.FILL })
                    paint.style = Paint.Style.STROKE
                }
            }
        }
        canvas.restore()
    }

    override fun setAlpha(alpha: Int) { paint.alpha = alpha }
    override fun setColorFilter(filter: ColorFilter?) { paint.colorFilter = filter }
    @Deprecated("Drawable's") override fun getOpacity() = PixelFormat.TRANSLUCENT
}
