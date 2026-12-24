package com.netmaru.rea

import android.app.AlertDialog
import android.text.Editable
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Toast
import com.netmaru.rea.engine.DictionaryEngine
import com.netmaru.rea.engine.HangulComposer
import com.netmaru.rea.engine.Language
import com.netmaru.rea.engine.RomajiComposer
import com.netmaru.rea.engine.UserDictionary

/** The intro's dark green and cream, the same day and night. */
const val INTRO_INK = 0xFF16211D.toInt()
private const val INTRO_PAPER = 0xFFF6F3EA.toInt()
/** The guide's tag, so the activity knows it is showing. */
const val GUIDE = "guide"

/** What to type for a word in each language: the intro's demo and the practice tab's examples. */
private val EXAMPLES = listOf(
    Triple("dkssudgktpdy", "안녕하세요", listOf(Language.KOREAN)),
    Triple("hello", "hello", listOf(Language.ENGLISH)),
    Triple("arigatou", "ありがとう", listOf(Language.JAPANESE)),
    Triple("githubdp", "github에", listOf(Language.KOREAN, Language.ENGLISH)),
)

private fun watcher(changed: () -> Unit) = object : TextWatcher {
    override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
    override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
    override fun afterTextChanged(s: Editable?) = changed()
}

/** First run, once: what the keyboard does, typing itself (no video). */
fun SettingsActivity.introScreen(): View {
    val demos = EXAMPLES.take(3)
    val keys = demos.map { ui.mono(" ", 13f, 0xFF9DB3A8.toInt()) }
    val words = demos.map { ui.text(" ", 19f, INTRO_PAPER, bold = true) }
    val demo = ui.column {
        background = ui.round(0xFF22312B.toInt(), 16)
        setPadding(ui.dp(18), ui.dp(16), ui.dp(18), ui.dp(8))
        demos.indices.forEach { addView(keys[it]); addView(words[it].apply { setPadding(0, 0, 0, ui.dp(10)) }) }
    }
    // The keys one at a time, each word forming as the keyboard would show it; then again.
    var word = 0
    var typed = 0
    val tick = object : Runnable {
        override fun run() {
            demos.forEachIndexed { i, (all, _, _) ->
                val shown = if (i < word) all else if (i == word) all.take(typed) else ""
                keys[i].text = shown.ifEmpty { " " }
                words[i].text = when (i) {
                    0 -> HangulComposer.compose(shown)?.text
                    2 -> RomajiComposer.compose(shown, partial = true).let { it.text + it.pending }
                    else -> shown
                }.orEmpty().ifEmpty { " " }
            }
            val wait = when {
                word >= demos.size -> { word = 0; typed = 0; 2400L } // all three shown: a pause, then from the start
                typed < demos[word].first.length -> { typed++; 110L }
                else -> { word++; typed = 0; 450L }
            }
            demo.postDelayed(this, wait)
        }
    }
    demo.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(v: View) { demo.post(tick) }
        override fun onViewDetachedFromWindow(v: View) { demo.removeCallbacks(tick) }
    })
    return ScrollView(this).apply {
        isFillViewport = true
        addView(ui.column {
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(ui.dp(28), ui.dp(56), ui.dp(28), ui.dp(28))
            addView(ui.text("한영일\n韓英日", 21f, INTRO_INK, bold = true).apply {
                gravity = Gravity.CENTER
                background = ui.round(INTRO_PAPER, 22)
            }, LinearLayout.LayoutParams(ui.dp(92), ui.dp(92)))
            addView(ui.text(tr("한국어 · 영어 · 일본어를\n전환 없이 한 자판으로", "韓国語・英語・日本語を\n切り替えなしで、ひとつのキーボードで", "Korean, English and Japanese\non one keyboard, no switching"),
                22f, INTRO_PAPER, bold = true).apply { gravity = Gravity.CENTER; setPadding(0, ui.dp(26), 0, ui.dp(26)); setLineSpacing(0f, 1.2f) })
            addView(demo, LinearLayout.LayoutParams(MATCH, WRAP))
            addView(View(context), LinearLayout.LayoutParams(1, 0, 1f))
            addView(ui.button(tr("시작하기", "はじめる", "Get started")) { nextFirstRun() }.apply {
                background = ui.round(INTRO_PAPER, 14); setTextColor(INTRO_INK)
                (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(28)
            })
        })
    }
}

/** The usual setups as cards, the one in use outlined. */
fun SettingsActivity.presetCards(selected: () -> List<Language>?, pick: (List<Language>) -> Unit): LinearLayout {
    val cards = ui.column()
    fun fill() {
        cards.removeAllViews()
        for ((title, order) in Prefs.presets) cards.addView(ui.card {
            val on = order == selected()
            background = ui.round(ui.card, 16, if (on) ui.green else ui.line, if (on) 2 else 1)
            addView(ui.text(title, 16f, bold = true))
            isSelected = on
            setOnClickListener { pick(order); fill() }
        })
    }
    fill()
    return cards
}

/** First run, after the intro: the language order, as one screen. */
fun SettingsActivity.languageChoiceScreen(): View {
    // what is saved if it is one of the four; on a new install, the phone's language first
    var choice: List<Language>? = Prefs.presets.map { it.second }.let { all ->
        if (prefs.contains("languages")) all.firstOrNull { it == Prefs.order(prefs) }
        else all[if (java.util.Locale.getDefault().language == "ja") 1 else 0]
    }
    return ui.page {
        addView(ui.title(tr("주로 어떻게\n입력하나요?", "ふだん、どう\n入力しますか？", "How do you\nusually type?")))
        addView(ui.hint(tr("나중에 설정에서 바꿀 수 있습니다.", "あとで設定から変えられます。", "You can change this later in Settings.")).apply { setPadding(0, ui.dp(6), 0, ui.dp(6)) })
        addView(presetCards({ choice }) { choice = it; Prefs.setOrder(prefs, it) }) // saved at once: a rotation keeps it
        addView(ui.button(tr("다음", "次へ", "Next")) {
            choice?.let { Prefs.setOrder(prefs, it) }
            nextFirstRun()
        }.apply { (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(22) })
    }
}

/** Turning the keyboard on: the steps, the system's two screens, and the pictures for who wants
 *  them. On the home tab ([closable]) until the keyboard is on and chosen, or ✕. */
fun SettingsActivity.guideScreen(closable: Boolean): View {
    val on = keyboardOn()
    val chosen = on && keyboardChosen()
    fun step(n: Int, done: Boolean, head: String, detail: String) = ui.row {
        gravity = Gravity.TOP
        setPadding(0, ui.dp(7), 0, ui.dp(7))
        addView(ui.text(if (done) "✓" else n.toString(), 12f, ui.onGreen, bold = true).apply {
            gravity = Gravity.CENTER; background = ui.round(if (done) ui.dim else ui.green, 12)
        }, LinearLayout.LayoutParams(ui.dp(24), ui.dp(24)).apply { marginEnd = ui.dp(12) })
        add(ui.column { addView(ui.text(head, 15f, bold = true)); addView(ui.hint(detail)) }, 1f)
    }
    val settings = tr("키보드 설정 열기", "キーボード設定を開く", "Open keyboard settings")
    val picker = tr("입력 방법 고르기", "入力方法を選ぶ", "Choose input method")
    return ui.page {
        addView(ui.row {
            if (!closable) addView(backArrow())
            add(ui.title(tr("한영일 키보드 켜기", "KoEnJa をオンにする", "Turn on KoEnJa")).apply { if (!closable) textSize = 22f }, 1f)
            if (closable) addView(ui.text("✕", 15f).apply {
                gravity = Gravity.CENTER; background = ui.round(ui.line, 17)
                contentDescription = tr("닫기", "閉じる", "Close")
                setOnClickListener { local.edit().putBoolean("guideDismissed", true).apply(); render() }
            }, LinearLayout.LayoutParams(ui.dp(34), ui.dp(34)))
        })
        addView(ui.card {
            addView(step(1, on, tr("설정에서 한영일 키보드를 켜세요", "設定で KoEnJa キーボードをオンにします", "Turn on the KoEnJa keyboard in Settings"),
                tr("「$settings」 → 한영일", "「$settings」→ KoEnJa", "“$settings” → KoEnJa")))
            addView(step(2, on, tr("주의 창에서 확인을 누르세요", "注意の画面で OK を押します", "Tap OK on the notice"),
                tr("입력한 내용은 기기 밖으로 보내지 않습니다", "入力した内容は端末の外に送りません", "What you type never leaves the phone")))
            addView(step(3, chosen, tr("입력 방법으로 한영일을 고르세요", "入力方法で KoEnJa を選びます", "Pick KoEnJa as the input method"),
                tr("「$picker」 → 한영일", "「$picker」→ KoEnJa", "“$picker” → KoEnJa")))
            // the next thing to do is the green one
            addView(ui.button(settings, primary = !on) { openKeyboardSettings() })
            addView(ui.button(picker, primary = on) { input.showInputMethodPicker() })
        })
        val details = ui.column {
            visibility = View.GONE
            fun picture(text: String, image: Int) {
                addView(ui.hint(text).apply { setPadding(0, ui.dp(14), 0, ui.dp(6)) })
                addView(ImageView(context).apply { setImageResource(image); adjustViewBounds = true },
                    LinearLayout.LayoutParams(ui.dp(280), WRAP))
            }
            picture(tr("1. 「키보드 설정 열기」를 누르고 목록에서 한영일을 켭니다.", "1. 「キーボード設定を開く」を押し、一覧で KoEnJa をオンにします。", "1. Tap “Open keyboard settings” and turn on KoEnJa in the list."), R.drawable.setup_1)
            picture(tr("2. 주의 창에서 확인을 누릅니다. 입력한 내용은 기기 밖으로 보내지 않습니다.", "2. 注意の画面で OK を押します。入力した内容は端末の外に送りません。", "2. Tap OK on the notice. What you type never leaves the phone."), R.drawable.setup_2)
            picture(tr("3. 「입력 방법 고르기」를 누르고 한영일을 고릅니다.", "3. 「入力方法を選ぶ」を押し、KoEnJa を選びます。", "3. Tap “Choose input method” and pick KoEnJa."), R.drawable.setup_3)
        }
        addView(ui.card {
            val arrow = ui.text("⌄", 18f, ui.dim)
            addView(ui.row {
                add(ui.text(tr("조금 더 상세한 설정 방법", "もう少し詳しい設定方法", "Step-by-step with pictures"), 15f, bold = true), 1f)
                addView(arrow)
                setOnClickListener {
                    val open = details.visibility != View.VISIBLE
                    details.visibility = if (open) View.VISIBLE else View.GONE
                    arrow.rotation = if (open) 180f else 0f
                }
            })
            addView(details)
        })
    }.apply { tag = GUIDE }
}

/** ‹ back to the settings list. */
fun SettingsActivity.backArrow() = ui.text("‹", 30f, ui.green).apply {
    setPadding(0, 0, ui.dp(14), ui.dp(4))
    contentDescription = tr("뒤로", "戻る", "Back")
    setOnClickListener { show(SETTINGS) }
}

/** The dictionary's words as the list shows them: the ones that decide (added by hand, or learned
 *  for good), newest first. A word corrected only once is still a guess and isn't listed. */
private fun SettingsActivity.words(): List<UserDictionary.Entry> = DictionaryEngine.entries(dictionaryFile).filter { it.wins }.reversed()

private val UserDictionary.Entry.added get() = source == UserDictionary.Source.USER
private val UserDictionary.Entry.reading get() = UserDictionary.reading(keys, language)

/** One word: ✦ learned or a pencil for added, the word in its language, and [end] at the right. */
private fun SettingsActivity.wordRow(entry: UserDictionary.Entry, end: String) = ui.row {
    setPadding(ui.dp(4), ui.dp(11), ui.dp(4), ui.dp(11))
    if (entry.added) addView(View(context).apply { background = LineIcon(PENCIL, ui.green) }, LinearLayout.LayoutParams(ui.dp(16), ui.dp(16)).apply { marginStart = ui.dp(7); marginEnd = ui.dp(7) })
    else addView(ui.text("✦", 15f, ui.green).apply { gravity = Gravity.CENTER }, LinearLayout.LayoutParams(ui.dp(30), WRAP))
    add(ui.text(entry.reading, 16f), 1f)
    addView(ui.text(end, 12f, ui.dim))
}

fun SettingsActivity.homeScreen(): View = ui.page {
    addView(ui.title(getString(R.string.app_name)))
    addView(ui.hint(tr("잘 사용하고 계신가요?", "お役に立っていますか？", "How is it going?")))
    val counts = WordCount.LANGUAGES.map { local.getInt(WordCount.key(it), 0) }
    addView(ui.card {
        addView(ui.hint(tr("지금까지 입력한 단어", "これまでに入力した単語", "Words typed so far")))
        addView(ui.text(WordCount.full(counts.sum()), 34f, bold = true))
        addView(ui.row {
            setPadding(0, ui.dp(8), 0, 0)
            WordCount.LANGUAGES.forEachIndexed { i, language ->
                addView(ui.column {
                    gravity = Gravity.CENTER
                    background = ui.round(ui.paper, 12)
                    setPadding(0, ui.dp(9), 0, ui.dp(9))
                    addView(ui.text(WordCount.short(counts[i]), 17f, bold = true).apply { gravity = Gravity.CENTER })
                    addView(ui.text(language.label, 12f, ui.dim).apply { gravity = Gravity.CENTER })
                }, LinearLayout.LayoutParams(0, WRAP, 1f).apply { if (i > 0) marginStart = ui.dp(8) })
            }
        })
    })
    addView(ui.card {
        addView(ui.row {
            add(ui.text(tr("사전", "辞書", "Words"), 16f, bold = true), 1f)
            addView(ui.text(tr("모두 보기 ›", "すべて見る ›", "See all ›"), 13f, ui.dim).apply { setPadding(ui.dp(12), ui.dp(4), 0, ui.dp(4)) })
            setOnClickListener { show(WORDS) }
        })
        val recent = words().take(5)
        recent.forEachIndexed { i, entry ->
            if (i > 0) addView(ui.divider())
            addView(wordRow(entry, if (entry.added) tr("직접", "手動", "Added") else tr("자동", "自動", "Learned")))
        }
        if (recent.isEmpty()) addView(ui.hint(tr("아직 단어가 없습니다. 전환 키(한あA)로 같은 단어를 두 번 고치면 자동으로 기억하고, 사전 탭에서 직접 넣을 수도 있습니다.",
            "まだ単語がありません。切り替えキー（한あA）で同じ単語を2回直すと自動で覚え、辞書タブで自分で追加もできます。",
            "No words yet. Fix the same word twice with the switch key (한あA) and it is remembered; you can also add words in the Words tab.")).apply { setPadding(0, ui.dp(8), 0, 0) })
    })
}

/** The keyboard's dictionary: what it learned and what was added by hand, to search, add to and
 *  delete from. The keyboard reads the file again when it next comes up. */
fun SettingsActivity.wordsScreen(): View {
    var filter = 0 // all, learned, added
    val selected = mutableSetOf<String>()
    val header = ui.row()
    val chips = ui.row()
    val list = ui.column()
    val search = ui.field(tr("단어 검색", "単語を検索", "Search words")).apply { isSingleLine = true; visibility = View.GONE }
    lateinit var fill: () -> Unit

    fun delete() = AlertDialog.Builder(this)
        .setMessage(tr("단어 ${selected.size}개를 사전에서 지울까요?", "単語 ${selected.size} 件を辞書から削除しますか？", "Delete ${selected.size} word(s) from the dictionary?"))
        .setNegativeButton(android.R.string.cancel, null)
        .setPositiveButton(tr("삭제", "削除", "Delete")) { _, _ ->
            DictionaryEngine.edit(dictionaryFile) { it.remove(selected) }
            selected.clear(); fill()
        }.show()

    fill = {
        val all = words()
        selected.retainAll(all.map { it.keys }.toSet())
        header.removeAllViews()
        fun action(label: String, color: Int, act: () -> Unit) = header.addView(ui.text(label, 15f, color, bold = true).apply {
            setPadding(ui.dp(14), ui.dp(8), 0, ui.dp(8)); setOnClickListener { act() }
        })
        if (selected.isEmpty()) {
            header.add(ui.title(tr("사전", "辞書", "Words")), 1f)
            action(tr("검색", "検索", "Search"), ui.green) {
                val open = search.visibility != View.VISIBLE
                search.visibility = if (open) View.VISIBLE else View.GONE
                if (open) { search.requestFocus(); input.showSoftInput(search, 0) } else search.text.clear()
            }
        } else {
            header.add(ui.title(tr("${selected.size}개 선택", "${selected.size} 件選択", "${selected.size} selected")).apply { textSize = 22f }, 1f)
            action(tr("삭제", "削除", "Delete"), ui.orange) { delete() }
            action(tr("취소", "キャンセル", "Cancel"), ui.dim) { selected.clear(); fill() }
        }
        chips.removeAllViews()
        listOf(tr("모두", "すべて", "All"), "✦ " + tr("자동 추가", "自動追加", "Learned"), tr("직접 추가", "手動追加", "Added")).forEachIndexed { i, label ->
            chips.addView(ui.chip(label, on = i == filter, icon = PENCIL.takeIf { i == 2 }) { filter = i; fill() })
        }
        val query = search.text.toString().trim().lowercase()
        val shown = all.filter { (filter == 0 || it.added == (filter == 2)) && (query.isEmpty() || query in it.reading.lowercase() || query in it.keys.lowercase()) }
        list.removeAllViews()
        // ponytail: every row is a view; a ListView once dictionaries run to thousands of words
        if (shown.isNotEmpty()) list.addView(ui.card {
            setPadding(ui.dp(10), ui.dp(4), ui.dp(12), ui.dp(4))
            shown.forEachIndexed { i, entry ->
                if (i > 0) addView(ui.divider())
                // the keys beside a word that isn't its own keys
                addView(wordRow(entry, if (entry.language == Language.ENGLISH) "" else entry.keys).apply {
                    if (entry.keys in selected) background = ui.round(ui.mint, 10)
                    fun toggle() { if (!selected.add(entry.keys)) selected.remove(entry.keys); fill() }
                    setOnLongClickListener { toggle(); true }
                    setOnClickListener { if (selected.isNotEmpty()) toggle() }
                })
            }
        }) else list.addView(ui.hint(
            if (all.isEmpty()) tr("아직 단어가 없습니다. ＋로 넣거나, 키보드의 전환 키(한あA)로 같은 단어를 두 번 고치면 자동으로 들어옵니다.",
                "まだ単語がありません。＋で追加するか、キーボードの切り替えキー（한あA）で同じ単語を2回直すと自動で入ります。",
                "No words yet. Add one with ＋, or fix the same word twice with the keyboard's switch key (한あA).")
            else tr("해당하는 단어가 없습니다.", "該当する単語がありません。", "No matching words.")).apply { setPadding(ui.dp(4), ui.dp(20), ui.dp(4), 0) })
        if (all.isNotEmpty() && selected.isEmpty()) list.addView(ui.hint(tr("길게 누르면 선택해서 지울 수 있습니다.", "長押しで選んで削除できます。", "Long-press a word to select and delete.")).apply {
            setPadding(ui.dp(4), ui.dp(12), ui.dp(4), 0)
        })
    }
    search.addTextChangedListener(watcher { fill() })
    fill()
    refresh = fill
    return FrameLayout(this).apply {
        addView(ui.page {
            addView(header)
            addView(search)
            addView(HorizontalScrollView(context).apply { isHorizontalScrollBarEnabled = false; setPadding(0, ui.dp(10), 0, 0); addView(chips) })
            addView(list)
        })
        addView(ui.text("+", 30f, ui.onGreen).apply {
            gravity = Gravity.CENTER; includeFontPadding = false
            background = ui.round(ui.green, 28); elevation = ui.dp(6).toFloat()
            contentDescription = tr("단어 추가", "単語を追加", "Add a word")
            setOnClickListener { addWordDialog(fill) }
        }, FrameLayout.LayoutParams(ui.dp(56), ui.dp(56), Gravity.BOTTOM or Gravity.END).apply { setMargins(0, 0, ui.dp(22), ui.dp(88)) })
    }
}

/** A word typed as it reads; the keys and language are worked out (WordEntry.derive) and shown
 *  before it is added. Japanese is typed in romaji with its switch on, or straight in hiragana (an entry reads as hiragana). */
private fun SettingsActivity.addWordDialog(done: () -> Unit) {
    val word = ui.field(tr("단어 (예: 시즈모, cizmo)", "単語（例：시즈모、cizmo）", "Word (e.g. 시즈모, cizmo)")).apply { isSingleLine = true }
    val preview = ui.hint("")
    var japanese = false
    fun derived() = WordEntry.derive(word.text.toString(), japanese)
    fun show() {
        val entry = derived()
        preview.text = when {
            entry != null -> "${UserDictionary.reading(entry.first, entry.second)}  ·  ${entry.second.label}  ·  ${entry.first}"
            word.text.isBlank() -> tr("한글은 한국어, 영문자는 영어 단어로 들어갑니다.", "ハングルは韓国語、英字は英語の単語として入ります。", "Hangul is added as Korean, letters as English.")
            else -> tr("넣을 수 없는 단어입니다. 한글, 영문자, 또는 히라가나만 쓸 수 있습니다(띄어쓰기·숫자 제외, ${WordEntry.LONGEST}타 이내).",
                "追加できない単語です。ハングル、英字、ひらがなだけ使えます（空白・数字を除く、${WordEntry.LONGEST} 打以内）。",
                "Can't add this. Use Hangul, letters or hiragana only (no spaces or digits, up to ${WordEntry.LONGEST} keys).")
        }
    }
    word.addTextChangedListener(watcher { show() })
    show()
    val dialog = AlertDialog.Builder(this).setTitle(tr("단어 추가", "単語を追加", "Add a word"))
        .setView(ui.column {
            setPadding(ui.dp(24), ui.dp(8), ui.dp(24), 0)
            addView(word)
            if (Language.JAPANESE in Prefs.order(prefs)) addView(ui.toggle(tr("일본어 (로마자로 입력: shinjuku)", "日本語（ローマ字で入力：shinjuku）", "Japanese (type romaji: shinjuku)"), false) { japanese = it; show() })
            addView(preview)
        })
        .setNegativeButton(android.R.string.cancel, null)
        .setPositiveButton(tr("추가", "追加", "Add"), null).create()
    word.requestFocus()
    dialog.window?.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_STATE_VISIBLE)
    dialog.show()
    // set after show(): a word that can't be added keeps the dialog open
    dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
        val (keys, language) = derived() ?: return@setOnClickListener
        if (DictionaryEngine.entries(dictionaryFile).any { it.keys == keys && it.language == language && it.source == UserDictionary.Source.USER }) {
            Toast.makeText(this, tr("이미 넣은 단어입니다.", "すでに追加した単語です。", "Already added."), Toast.LENGTH_SHORT).show()
            return@setOnClickListener
        }
        DictionaryEngine.edit(dictionaryFile) { it.add(keys, language) } // a learned word with these keys becomes this one
        dialog.dismiss(); done()
    }
}

/** A field to try the keyboard in, and words to copy with the keys that type them. */
fun SettingsActivity.practiceScreen(): View {
    val field = ui.field(tr("여기에 써 보세요", "ここに打ってみてください", "Type here"), 19f)
    val keys = ui.mono("", 18f)
    val how = ui.card { visibility = View.GONE; addView(ui.hint(tr("이렇게 치세요", "こう打ちます", "Type this"))); addView(keys) }
    val order = Prefs.order(prefs)
    return ui.page(pinned = ui.column {
        addView(ui.title(tr("연습", "練習", "Practice")))
        addView(field)
    }) {
        if (!(keyboardOn() && keyboardChosen())) addView(ui.card {
            addView(ui.hint(tr("지금은 다른 키보드가 선택되어 있습니다.", "いまは別のキーボードが選ばれています。", "Another keyboard is selected right now.")))
            addView(if (keyboardOn()) ui.button(tr("입력 방법 고르기", "入力方法を選ぶ", "Choose input method")) { input.showInputMethodPicker() }
                else ui.button(tr("키보드 켜는 법", "キーボードをオンにする方法", "How to turn it on")) { show(SETTINGS, "guide") })
        })
        addView(ui.section(tr("따라 쳐 보기", "まねして打つ", "Try these")).apply { setPadding(0, ui.dp(14), 0, ui.dp(8)) })
        addView(HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            addView(ui.row {
                for ((typing, word, needs) in EXAMPLES) if (order.containsAll(needs)) addView(ui.chip(word, soft = true) {
                    keys.text = typing
                    how.visibility = View.VISIBLE
                    field.requestFocus(); input.showSoftInput(field, 0)
                })
            })
        })
        addView(how)
    }
}
