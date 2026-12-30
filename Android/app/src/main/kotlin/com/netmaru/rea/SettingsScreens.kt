package com.netmaru.rea

import android.app.AlertDialog
import android.content.Intent
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.Toast

/** The settings tab: each group of settings on its own screen (the ids [settingsScreen] takes). */
fun SettingsActivity.settingsList(): View = ui.page {
    addView(ui.title(tr("설정", "設定", "Settings")))
    fun group(name: String, rows: List<Triple<String, String, String>>) {
        addView(ui.section(name))
        addView(ui.card {
            (layoutParams as LinearLayout.LayoutParams).topMargin = ui.dp(6)
            setPadding(ui.dp(16), ui.dp(2), ui.dp(12), ui.dp(2))
            rows.forEachIndexed { i, (id, label, value) ->
                if (i > 0) addView(ui.divider())
                addView(ui.row {
                    setPadding(0, ui.dp(14), 0, ui.dp(14))
                    add(ui.text(label), 1f)
                    addView(ui.text("$value  ›".trim(), 14f, ui.dim))
                    setOnClickListener { show(SETTINGS, id) }
                })
            }
        })
    }
    val shaped = KeyShape.SETTINGS.any { prefs.contains(it.first) } || prefs.contains("kbHue")
    group(tr("키보드", "キーボード", "Keyboard"), listOf(
        Triple("languages", tr("주 사용 언어", "よく使う言語", "Your languages"), Prefs.order(prefs).joinToString(" · ") { it.mark }),
        Triple("options", tr("입력 옵션", "入力オプション", "Input options"), ""),
        Triple("shape", tr("키보드 모양", "キーボードの形", "Keyboard shape"), if (shaped) tr("직접 설정", "カスタム", "Custom") else tr("기본", "標準", "Default")),
        Triple("feedback", tr("진동과 소리", "振動と音", "Haptics and sound"), ""),
    ))
    group(tr("개인 설정", "個人設定", "Personal"), listOf(
        Triple("shortcuts", tr("텍스트 단축어", "テキストショートカット", "Text shortcuts"), Prefs.shortcuts(prefs).size.let { if (it == 0) "" else it.toString() }),
        Triple("typing", tr("오타 도움", "入力の補助", "Typing assistance"), ""),
        Triple("backup", tr("설정 백업", "設定のバックアップ", "Settings backup"), ""),
    ))
    group(tr("지원", "サポート", "Support"), listOf(
        Triple("guide", tr("키보드 켜는 법", "キーボードをオンにする方法", "Turning the keyboard on"), ""),
        Triple("about", tr("개인정보 · 라이선스", "プライバシー・ライセンス", "Privacy and licenses"), ""),
    ))
}

/** One settings screen, by its id in [settingsList]. What each setting does and the keys it is
 *  saved under are as they were on the one long settings screen. */
fun SettingsActivity.settingsScreen(id: String): View {
    if (id == "guide") return guideScreen(closable = false)
    fun header(title: String) = ui.row { addView(backArrow()); add(ui.title(title).apply { textSize = 22f }, 1f) }
    fun LinearLayout.note(text: String) = addView(ui.hint(text).apply { setPadding(0, ui.dp(10), 0, ui.dp(4)) })
    fun LinearLayout.toggles(items: List<Triple<String, String, Boolean>>) = addView(ui.card {
        setPadding(ui.dp(16), ui.dp(4), ui.dp(12), ui.dp(4))
        items.forEachIndexed { i, (key, label, default) ->
            if (i > 0) addView(ui.divider())
            addView(ui.toggle(label, prefs.getBoolean(key, default)) { on -> prefs.edit().putBoolean(key, on).apply() })
        }
    })
    return when (id) {
        "languages" -> ui.page {
            addView(header(tr("주 사용 언어", "よく使う言語", "Your languages")))
            val current = ui.text("", 15f, ui.dim).apply { setPadding(0, ui.dp(12), 0, 0) }
            fun showOrder() { current.text = Prefs.order(prefs).withIndex().joinToString("  ") { "${it.index + 1} ${it.value.label}" } }
            showOrder()
            addView(current)
            addView(presetCards({ Prefs.order(prefs) }) { Prefs.setOrder(prefs, it); showOrder() })
            note(tr("위에 있는 언어일수록 애매한 단어(go → 해)가 그 언어로 입력됩니다. 영어는 항상 켜져 있습니다.", "上の言語ほど、あいまいな単語（go → 해）がその言語で入力されます。英語は常にオンです。", "The higher a language, the more an ambiguous word (go → 해) goes to it. English is always on."))
        }
        "options" -> ui.page {
            addView(header(tr("입력 옵션", "入力オプション", "Input options")))
            toggles(Prefs.options)
            note(tr("Mac용 Seamtype과 같은 옵션입니다. 라이브 변환을 켜면 치는 동안 한자로 바뀌고, 끄면 위쪽 막대에서 한자를 고릅니다.", "Mac 版 Seamtype と同じオプションです。ライブ変換をオンにすると打ちながら漢字になり、オフでは上のバーから漢字を選びます。", "The same options as Seamtype for Mac. With live conversion on, kanji appear as you type; off, you pick them from the bar above."))
        }
        "feedback" -> ui.page {
            addView(header(tr("진동과 소리", "振動と音", "Haptics and sound")))
            toggles(Prefs.feedback)
        }
        "shape" -> shapeScreen(header(tr("키보드 모양", "キーボードの形", "Keyboard shape")))
        "typing" -> ui.page {
            addView(header(tr("오타 도움", "入力の補助", "Typing assistance")))
            toggles(listOf(
                Triple("suggestions", tr("추천 단어와 자동 고침", "候補の単語と自動修正", "Suggestions and autocorrection"), true),
                Triple("dictionary", tr("내 사전 사용", "マイ辞書を使う", "Use my dictionary"), true),
            ))
            note(tr("키를 칠 때마다 계산합니다. 입력이 느리게 느껴지면 꺼 보세요. 끈 기능은 계산하지 않습니다. 내 사전을 끄면 키보드가 사전 탭의 단어를 읽지도 찾지도 않고 새로 배우지도 않습니다(단어는 지워지지 않습니다).",
                "キーを打つたびに計算します。入力が遅く感じたらオフにしてみてください。オフの機能は計算しません。マイ辞書をオフにすると、キーボードは辞書タブの単語を読まず、探さず、新しく覚えません（単語は消えません）。",
                "Computed on every key. If typing feels slow, try turning these off; what is off is not computed. With my dictionary off, the keyboard neither reads nor looks up the words in the Dictionary tab and learns no new ones (the words are kept)."))
            toggles(listOf(
                Triple("nearbyKeys", tr("주변 키 후보", "隣のキーの候補", "Nearby-key suggestions"), true),
                Triple("adaptToTouch", tr("내 터치에 맞추기", "タッチに合わせる", "Adapt to my touch"), true),
                Triple("swipeSymbols", tr("위로 쓸어 기호 입력", "上にスワイプで記号", "Swipe up for symbols"), true),
            ))
            note(tr("주변 키 후보: 맞는 단어라도 옆 키 쪽을 눌렀으면 그 키로 바꾼 단어를 위쪽 막대에 보여 줍니다(자동으로 바꾸지 않음). 내 터치에 맞추기: 그런 후보를 고르면 키마다 누른 위치를 기억하고, 한 키에 8번 쌓이면 그 키의 인식 범위를 조금 옮깁니다. 비밀번호 칸에서는 둘 다 꺼집니다. 글자 키를 위로 쓸면 키 구석의 기호가, 스페이스를 누른 채 옆으로 밀면 커서가 움직입니다.",
                "隣のキーの候補：正しい単語でも隣のキー寄りを押したときは、そのキーにした単語を上のバーに出します（自動では変えません）。タッチに合わせる：その候補を選ぶとキーごとに押した位置を覚え、1つのキーで8回たまるとそのキーの範囲を少し動かします。パスワード欄ではどちらもオフです。文字キーを上にスワイプするとキーの隅の記号が、スペースを押したまま横に動かすとカーソルが動きます。",
                "Nearby-key suggestions: even for a correct word, a touch toward a neighbor key offers the word that key makes in the bar (never put in by itself). Adapt to my touch: picking one remembers where you touched each key; after 8 for a key, its touch area moves a little. Both are off in password fields. Swipe up on a letter for the symbol in its corner; hold space and slide to move the cursor."))
            addView(ui.button(tr("터치 기록 지우기", "タッチの記録を消す", "Clear touch learning"), primary = false) {
                TouchCalibration.clear(prefs)
                Toast.makeText(context, tr("지웠습니다.", "消しました。", "Cleared."), Toast.LENGTH_SHORT).show()
            })
        }
        "shortcuts" -> shortcutsScreen(header(tr("텍스트 단축어", "テキストショートカット", "Text shortcuts")))
        "backup" -> ui.page {
            addView(header(tr("설정 백업", "設定のバックアップ", "Settings backup")))
            // Backup: the settings (not what was typed or learned as words) to a file and back.
            note(tr("설정, 키보드 모양, 단축어, 터치 기록만 저장합니다. 입력한 글과 학습한 단어는 넣지 않습니다. 기기의 Google 백업도 같은 범위만 백업합니다.",
                "設定、キーボードの形、ショートカット、タッチの記録だけを保存します。入力した文章や学習した単語は入れません。端末の Google バックアップも同じ範囲だけです。",
                "Saves the settings, keyboard shape, shortcuts and touch learning only, never what you typed or the words learned. The phone's Google backup takes the same."))
            addView(ui.button(tr("파일로 내보내기", "ファイルに書き出す", "Export to a file")) { exportSettings() })
            addView(ui.button(tr("파일에서 복원", "ファイルから復元", "Restore from a file"), primary = false) { restoreSettings() })
        }
        else -> ui.page {
            addView(header(tr("개인정보 · 라이선스", "プライバシー・ライセンス", "Privacy and licenses")))
            addView(ui.section(tr("개인정보", "プライバシー", "Privacy")))
            note(tr("입력한 내용은 기기 밖으로 보내지 않습니다. 학습한 단어·한자 선택·터치 기록은 이 기기에만 저장되고, 비밀번호 칸에서는 학습하지 않습니다. 홈의 단어 수는 개수만 세며, 이 기기에만 있습니다.",
                "入力した内容は端末の外に送りません。学習した単語・漢字の選択・タッチの記録はこの端末にだけ保存され、パスワード欄では学習しません。ホームの単語数は数だけを数え、この端末にだけあります。",
                "Nothing you type leaves the phone. Learned words, kanji picks and touch learning stay on this device, and password fields teach nothing. The word count on Home is a number only, kept on this device."))
            addView(ui.button(tr("개인정보 처리방침 보기", "プライバシーポリシーを見る", "View the privacy policy"), primary = false) {
                startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(tr("https://cizmo.net/rea/privacy.ko", "https://cizmo.net/rea/privacy.ja", "https://cizmo.net/rea/privacy.en"))))
            })
            addView(ui.section(tr("오픈소스 라이선스", "オープンソースライセンス", "Open-source licenses")))
            note(tr("KoEnJa의 언어 엔진은 Araso(MIT 라이선스, github.com/nyttastudio/araso)를 바탕으로 합니다.", "KoEnJa の言語エンジンは Araso（MIT ライセンス、github.com/nyttastudio/araso）をもとにしています。", "The KoEnJa language engine is based on Araso (MIT License, github.com/nyttastudio/araso)."))
            addView(ui.button(tr("라이선스 전문 보기", "ライセンス全文を見る", "View full licenses"), primary = false) {
                val text = listOf("THIRD_PARTY_NOTICES.txt", "mozc.dic.LICENSE.txt")
                    .joinToString("\n\n") { assets.open(it).bufferedReader().use { r -> r.readText() } }
                val pad = ui.dp(16)
                AlertDialog.Builder(context).setTitle(tr("오픈소스 라이선스", "オープンソースライセンス", "Open-source licenses"))
                    .setView(ScrollView(context).apply { addView(ui.text(text, 13f).apply { setPadding(pad, pad, pad, pad); setTextIsSelectable(true) }) })
                    .setPositiveButton(android.R.string.ok, null).show()
            })
        }
    }
}

/** The keyboard's shape, under a try field that stays put: open the keyboard there and it changes as you drag. */
private fun SettingsActivity.shapeScreen(header: View): View = ui.page(pinned = ui.column {
    addView(header)
    addView(ui.field("dkssudgktpdy / hello / kanjihenkan"))
}) {
    addView(ui.hint(tr("위 칸에서 키보드를 연 채로 움직이면 바로 바뀝니다.", "上の欄でキーボードを開いたまま動かすと、すぐに変わります。", "Open the keyboard in the field above and it changes as you drag.")))
    val names = mapOf(
        "kbHeight" to tr("키 높이", "キーの高さ", "Key height"), "kbBottom" to tr("아래 여백", "下の余白", "Space below"),
        "kbArc" to tr("가운데·양끝 높낮이", "中央・両端の高さ", "Middle and edge height"), "kbGap" to tr("키 간격", "キーの間隔", "Key spacing"),
        "kbRowGap" to tr("줄 간격", "行の間隔", "Row spacing"), "kbRadius" to tr("모서리 둥글기", "角の丸み", "Corner radius"),
        "kbSideKeys" to tr("Shift·Delete 너비", "Shift・Delete の幅", "Shift and Delete width"),
    )
    val sliders = mutableListOf<() -> Unit>()
    fun slider(label: String, steps: Int, get: () -> Int, show: (Int) -> String, set: (Int) -> Unit) {
        val title = ui.text("", 14f).apply { setPadding(0, ui.dp(14), 0, ui.dp(2)) }
        addView(title)
        addView(SeekBar(context).apply {
            max = steps
            fun refresh() { progress = get(); title.text = "$label  ${show(progress)}" }
            refresh()
            sliders += ::refresh
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(bar: SeekBar, value: Int, fromUser: Boolean) {
                    if (!fromUser) return
                    set(value); title.text = "$label  ${show(value)}"
                }
                override fun onStartTrackingTouch(bar: SeekBar) {}
                override fun onStopTrackingTouch(bar: SeekBar) {}
            })
        })
    }
    for ((key, range, default) in KeyShape.SETTINGS) {
        val (min, max, step) = range
        fun value(i: Int) = min + i * step
        slider(names.getValue(key), Math.round((max - min) / step), { Math.round((prefs.getFloat(key, default) - min) / step) },
            { i -> if (key == "kbHeight" || key == "kbSideKeys") "×%.2f".format(value(i)) else "%.0f dp".format(value(i)) },
            { i -> prefs.edit().putFloat(key, value(i)).apply() })
    }
    // 0: the system keyboard's grays; then every 10° of hue
    slider(tr("색", "色", "Color"), 36, { prefs.getInt("kbHue", -1).let { if (it < 0) 0 else it / 10 + 1 } },
        { i -> if (i == 0) tr("기본", "標準", "Default") else "${(i - 1) * 10}°" },
        { i -> prefs.edit().putInt("kbHue", if (i == 0) -1 else (i - 1) * 10).apply() })
    addView(ui.button(tr("모양 기본값으로", "形を標準に戻す", "Reset the shape"), primary = false) {
        prefs.edit().apply { KeyShape.SETTINGS.forEach { remove(it.first) }; remove("kbHue") }.apply()
        sliders.forEach { it() }
    })
}

/** Text shortcuts: typed keys offer a saved phrase in the bar. */
private fun SettingsActivity.shortcutsScreen(header: View): View = ui.page {
    addView(header)
    addView(ui.hint(tr("단축어를 치면 위쪽 막대에 문장이 나오고, 누르면 입력됩니다. 예: brb → Be right back",
        "ショートカットを打つと上のバーに文が出て、押すと入力されます。例：brb → Be right back",
        "Type a shortcut and its phrase shows in the bar; tap it to put it in. Example: brb → Be right back")).apply { setPadding(0, ui.dp(10), 0, 0) })
    val shortcutList = ui.card { setPadding(ui.dp(16), ui.dp(4), ui.dp(12), ui.dp(4)) }
    fun showShortcuts() {
        shortcutList.removeAllViews()
        val all = Prefs.shortcuts(prefs)
        shortcutList.visibility = if (all.isEmpty()) View.GONE else View.VISIBLE
        all.forEachIndexed { i, (keys, phrase) ->
            if (i > 0) shortcutList.addView(ui.divider())
            shortcutList.addView(ui.row {
                add(ui.text("$keys  →  $phrase").apply { setPadding(0, ui.dp(12), 0, ui.dp(12)) }, 1f)
                addView(ui.text(tr("삭제", "削除", "Delete"), 14f, ui.orange, bold = true).apply {
                    setPadding(ui.dp(14), ui.dp(10), ui.dp(4), ui.dp(10))
                    setOnClickListener { Prefs.setShortcuts(prefs, Prefs.shortcuts(prefs).filter { it.first != keys }); showShortcuts() }
                })
            })
        }
    }
    showShortcuts()
    addView(shortcutList)
    val newKeys = ui.field("brb").apply { isSingleLine = true }
    val newPhrase = ui.field(tr("문구 (예: Be right back)", "文（例：Be right back）", "Phrase (e.g. Be right back)")).apply { isSingleLine = true }
    addView(ui.card {
        addView(newKeys); addView(newPhrase)
        addView(ui.button(tr("단축어 추가", "ショートカットを追加", "Add shortcut")) {
            val keys = newKeys.text.toString().trim().lowercase()
            val phrase = newPhrase.text.toString().trim()
            // letters only (a-z): what reaches the word being typed; digits go to the app as typed
            if (keys.isEmpty() || phrase.isEmpty() || keys.any { it !in 'a'..'z' } || keys.length > 32 || phrase.length > 500) return@button
            val all = Prefs.shortcuts(prefs).filter { it.first != keys } + (keys to phrase)
            // what a settings file can hold back (SettingsBackup.restore)
            if (all.sumOf { it.first.length + it.second.length + 2 } > SettingsBackup.MAX_SHORTCUT_CHARS) {
                Toast.makeText(context, tr("단축어가 너무 많습니다.", "ショートカットが多すぎます。", "Too many shortcuts."), Toast.LENGTH_SHORT).show()
                return@button
            }
            Prefs.setShortcuts(prefs, all)
            newKeys.text.clear(); newPhrase.text.clear(); showShortcuts()
        })
    })
}
