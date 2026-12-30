package com.netmaru.rea

import android.app.Activity
import android.content.Intent
import android.content.SharedPreferences
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import com.netmaru.rea.engine.Resources
import java.io.File

private const val EXPORT = 1
private const val IMPORT = 2
const val HOME = 0
const val WORDS = 1
const val PRACTICE = 2
const val SETTINGS = 3

/** The app: an intro and a language choice the first time, then four tabs under a floating bar
 *  (home, the dictionary, practice, the settings and their screens: Screens.kt, SettingsScreens.kt). */
class SettingsActivity : Activity() {
    lateinit var ui: Ui
        private set
    val prefs: SharedPreferences by lazy { Prefs.of(this) }
    /** The word counts and what was shown once (Prefs.local). */
    val local: SharedPreferences by lazy { Prefs.local(this) }
    /** The keyboard's dictionary (Typist's learningFile). */
    val dictionaryFile get() = File(filesDir, "learning.txt")
    val input: InputMethodManager get() = getSystemService(InputMethodManager::class.java)

    private lateinit var root: FrameLayout
    private lateinit var content: FrameLayout
    private lateinit var bar: LinearLayout
    private var keyboardUp = false
    /** 0: the tabs; 1: the intro; 2: the language choice (both once, before the keyboard is on). */
    private var firstRun = 0
    var tab = HOME
        private set
    /** The settings screen open over the settings tab. */
    var sub: String? = null
        private set
    /** Set by the screen showing: re-reads what may have changed while the app was away. */
    var refresh: (() -> Unit)? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ui = Ui(this)
        val assets = applicationContext.assets // not this component: the engine keeps the lambda
        Resources.open = { name -> runCatching { assets.open(name) }.getOrNull() } // as the keyboard sets it
        if (!local.getBoolean("introDone", false)) {
            // someone who already turned the keyboard on (an update) has no use for the intro
            if (keyboardOn()) local.edit().putBoolean("introDone", true).apply() else firstRun = 1
        }
        savedInstanceState?.let { tab = it.getInt("tab"); sub = it.getString("sub"); firstRun = it.getInt("firstRun") }

        content = FrameLayout(this)
        bar = LinearLayout(this).apply {
            background = ui.round(ui.card, 30, ui.line)
            elevation = ui.dp(10).toFloat()
            setPadding(ui.dp(5), ui.dp(5), ui.dp(5), ui.dp(5))
        }
        root = FrameLayout(this).apply {
            addView(content, FrameLayout.LayoutParams(MATCH, MATCH))
            addView(bar, FrameLayout.LayoutParams(MATCH, ui.dp(62), Gravity.BOTTOM).apply { setMargins(ui.dp(16), 0, ui.dp(16), ui.dp(12)) })
            // Drawn under the system bars (Android 15 and later do so anyway): their insets and the
            // keyboard's are padding here, and the tab bar steps aside while the keyboard is up.
            setOnApplyWindowInsetsListener { view, insets ->
                val (left, top, right, bottom) = if (Build.VERSION.SDK_INT >= 30) {
                    val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
                    val keyboard = insets.getInsets(WindowInsets.Type.ime())
                    keyboardUp = insets.isVisible(WindowInsets.Type.ime())
                    listOf(bars.left, bars.top, bars.right, maxOf(bars.bottom, keyboard.bottom))
                } else {
                    @Suppress("DEPRECATION")
                    listOf(insets.systemWindowInsetLeft, insets.systemWindowInsetTop, insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
                        .also { keyboardUp = it[3] > ui.dp(120) } // the keyboard, not the navigation bar
                }
                view.setPadding(left, top, right, bottom)
                showBar()
                insets
            }
        }
        setContentView(root)
        render()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putInt("tab", tab); outState.putString("sub", sub); outState.putInt("firstRun", firstRun)
    }

    fun show(tab: Int, sub: String? = null) { this.tab = tab; this.sub = sub; render() }

    /** Builds the screen for where the app is. */
    fun render() {
        input.hideSoftInputFromWindow(root.windowToken, 0)
        refresh = null
        val intro = firstRun == 1
        root.setBackgroundColor(if (intro) INTRO_INK else ui.paper)
        @Suppress("DEPRECATION") // one path for every version since 26
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
            View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
            if (intro || ui.night) 0 else View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
        @Suppress("DEPRECATION")
        window.apply { statusBarColor = 0; navigationBarColor = 0 }
        content.removeAllViews()
        content.addView(when {
            intro -> introScreen()
            firstRun == 2 -> languageChoiceScreen()
            sub != null -> settingsScreen(sub!!)
            tab == WORDS -> wordsScreen()
            tab == PRACTICE -> practiceScreen()
            tab == SETTINGS -> settingsList()
            guideDue() -> guideScreen(closable = true).also { refresh = ::render }
            else -> homeScreen().also { refresh = ::render }
        })
        bar.removeAllViews()
        val labels = listOf(tr("홈", "ホーム", "Home"), tr("사전", "辞書", "Words"), tr("연습", "練習", "Practice"), tr("설정", "設定", "Settings"))
        labels.forEachIndexed { index, label ->
            val on = index == tab
            val color = if (on) 0xFFFFFFFF.toInt() else ui.dim
            bar.addView(ui.column {
                gravity = Gravity.CENTER
                if (on) background = ui.round(ui.orange, 26)
                addView(View(context).apply { background = LineIcon(index, color) }, LinearLayout.LayoutParams(ui.dp(22), ui.dp(22)))
                addView(ui.text(label, 11f, color, bold = true).apply { gravity = Gravity.CENTER })
                contentDescription = label
                setOnClickListener { show(index) }
            }, LinearLayout.LayoutParams(0, MATCH, 1f))
        }
        showBar()
    }

    private fun showBar() { bar.visibility = if (firstRun != 0 || keyboardUp) View.GONE else View.VISIBLE }

    /** First run, step 1 → 2 → the tabs. */
    fun nextFirstRun() {
        firstRun = if (firstRun == 1) 2 else 0
        if (firstRun == 0) local.edit().putBoolean("introDone", true).apply()
        render()
    }

    /** KoEnJa is turned on in the system's keyboard list. */
    fun keyboardOn() = input.enabledInputMethodList.any { it.packageName == packageName }

    /** KoEnJa is the keyboard in use. */
    fun keyboardChosen(): Boolean {
        val current = if (Build.VERSION.SDK_INT >= 34) input.currentInputMethodInfo?.packageName
            else Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)?.substringBefore('/')
        return current == packageName
    }

    /** The guide covers the home tab until the keyboard is on and chosen, or the guide is closed. */
    private fun guideDue() = !local.getBoolean("guideDismissed", false) && !(keyboardOn() && keyboardChosen())

    fun openKeyboardSettings() = startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))

    override fun onResume() {
        super.onResume()
        refresh?.invoke()
    }

    /** The system's keyboard picker is a window over the app, not a pause: back from it. */
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && tab == HOME && sub == null && firstRun == 0 && content.getChildAt(0)?.tag == GUIDE && !guideDue()) render()
    }

    @Deprecated("no AndroidX here; the manifest keeps Back coming this way")
    override fun onBackPressed() {
        when {
            firstRun == 2 -> { firstRun = 1; render() }
            firstRun == 0 && sub != null -> show(SETTINGS)
            firstRun == 0 && tab != HOME -> show(HOME)
            else -> @Suppress("DEPRECATION") super.onBackPressed()
        }
    }

    fun exportSettings() = @Suppress("DEPRECATION") startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT)
        .addCategory(Intent.CATEGORY_OPENABLE).setType("application/json").putExtra(Intent.EXTRA_TITLE, "koenja-settings.json"), EXPORT)

    fun restoreSettings() = @Suppress("DEPRECATION") startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT)
        .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), IMPORT)

    @Deprecated("startActivityForResult: no AndroidX here")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val uri = data?.data ?: return
        if (resultCode != RESULT_OK) return
        val done = runCatching {
            when (requestCode) {
                EXPORT -> contentResolver.openOutputStream(uri)!!.use { it.write(SettingsBackup.export(prefs).toByteArray()) }
                IMPORT -> SettingsBackup.restore(prefs, contentResolver.openInputStream(uri)!!.use {
                    val out = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(8192)
                    while (true) {
                        val n = it.read(buffer)
                        if (n < 0) break
                        out.write(buffer, 0, n)
                        require(out.size() <= SettingsBackup.MAX_BYTES) { "too big" }
                    }
                    out.toByteArray().decodeToString()
                })
            }
        }.isSuccess
        android.widget.Toast.makeText(this, if (done) tr("완료했습니다.", "完了しました。", "Done.") else tr("읽거나 쓰지 못했습니다.", "読み書きできませんでした。", "Couldn't read or write the file."), android.widget.Toast.LENGTH_SHORT).show()
        if (done && requestCode == IMPORT) recreate()
    }
}
