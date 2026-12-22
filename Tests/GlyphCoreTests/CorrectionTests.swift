import GlyphCore
import Testing

@Suite struct CorrectionTests {
    private func rules(_ pairs: [(String, String)]) -> [Correction] { pairs.map { Correction(heard: $0.0, meant: $0.1) } }

    @Test(arguments: [
        ("你通知一下 Cod。", "你通知一下 QA。", [("Cod", "QA")]),
        ("用鲲来写", "用 Qwen 来写", [("鲲", "Qwen")]),
        ("让克劳德扣的看一下", "让 Claude Code 看一下", [("克劳德扣的", "Claude Code")]),
        ("放到 github 上", "放到 GitHub 上", [("github", "GitHub")]),
        // A single character takes the word or name it is part of along.
        ("重新布署一下", "重新部署一下", [("布署", "部署")]),
        ("在飞叔上发", "在飞书上发", [("飞叔", "飞书")]),
        ("用可林生成视频", "用可灵生成视频", [("可林", "可灵")]),
        ("用通一千问写", "用通义千问写", [("通一千问", "通义千问")]),
        ("用通一前问写", "用通义千问写", [("通一前问", "通义千问")]),
        ("我们下周开会聊", "我们下周聚餐聊", [("开会", "聚餐")]),
        ("通知张伟", "通知章伟", [("张伟", "章伟")]),
        ("请陈思远看一下", "请陈思源看一下", [("陈思远", "陈思源")]),
        // One name with two mistakes, but not two names.
        ("张小明来了", "章小名来了", [("张小明", "章小名")]),
        ("请陈晓东看一下", "请程晓冬看一下", [("陈晓东", "程晓冬")]),
        ("飞叔和张伟", "飞书和章伟", [("飞叔", "飞书"), ("张伟", "章伟")]),
        // Without the word next to it.
        ("帮智普看一下", "帮智谱看一下", [("智普", "智谱")]),
        ("问张伟怎么办", "问章伟怎么办", [("张伟", "章伟")]),
        ("飞叔真好用", "飞书真好用", [("飞叔", "飞书")]),
        ("智普已到", "智谱已到", [("智普", "智谱")]),
        ("用蔚莱的车", "用蔚来的车", [("蔚莱", "蔚来")]),
        ("在飞叔群里说", "在飞书群里说", [("飞叔", "飞书")]),
        ("请李志群看一下", "请李治群看一下", [("李志群", "李治群")]),
        // With the surname.
        ("通知林小红开会", "通知林晓红开会", [("林小红", "林晓红")]),
        ("我们是 B 二 B 公司", "我们是 B2B 公司", [("B 二 B", "B2B")]),
        ("用 node js 写", "用 Node.js 写", [("node js", "Node.js")]),
        ("他会 c 加加。", "他会 C++。", [("c 加加", "C++")]),
        ("Code A 说 cloud 好用", "QA 说 Claude 好用", [("Code A", "QA"), ("cloud", "Claude")]),
        // The same mistake many times is one mistake, and punctuation is none.
        ("Cod 说 Cod 要 Cod 和 Cod", "QA 说 QA 要 QA 和 QA", [("Cod", "QA")]),
        ("通知 Cod 测一下然后上线好了告诉我我再看看", "通知 QA 测一下，然后上线，好了告诉我，我再看看。", [("Cod", "QA")]),
        ("用 GBT 4", "用 GPT-4", [("GBT 4", "GPT-4")]),
        ("用 GPT 4", "用 GPT4", [("GPT 4", "GPT4")]),
    ])
    func learnsTheWordThatWasCorrected(_ before: String, _ after: String, _ expected: [(String, String)]) {
        #expect(Corrections.learnable(from: before, to: after) == rules(expected))
    }

    @Test(arguments: [
        ("明天开会", "明天开会。"),
        ("我们周五上线", "我们周五正式上线"),
        ("一共 3 个", "一共 5 个"),
        ("他说可以", "她说可以"),
        ("做的好", "做得好"),
        ("他做的好", "她做得好"),
        ("你说的是那个方案", "你说的是哪个方案"),
        ("你在那里开会", "你在哪里开会"),
        ("我们明天在见", "我们明天再见"),
        ("下午三点开会", "下午四点开会"),
        ("下午三点开会", "下午 3 点开会"),
        ("周五上线", "周日上线"),
        ("Q3 的目标", "Q4 的目标"),
        ("用 GPT-4 写", "用 GPT-5 写"),
        ("发布 v2", "发布 v2.1"),
        ("明天开会", "后天开会"),
        ("上午开会", "下午开会"),
        ("让他在说一遍", "让她再说一遍"),
        ("房价有涨了", "房价又涨了"),
        ("再坐一次测试", "再做一次测试"),
        ("一起和茶", "一起喝茶"),
        // 李明 is not a word here.
        ("请小李明天来", "请小黎明天来"),
        ("明天开会", "明天开会"),
        ("今天天气不错，我们去公园吧，叫上小王", "周末去爬山怎么样？小李来不来，还有谁想一起"),
    ])
    func learnsNothingFromOtherEdits(_ before: String, _ after: String) {
        #expect(Corrections.learnable(from: before, to: after) == [])
    }

    @Test(arguments: [
        ("通知一下 Cod，cod 要测", "通知一下 QA，QA 要测"),
        // Whole words only.
        ("Codex 和 Barcod", "Codex 和 Barcod"),
        ("让克劳德扣的和克劳德 扣的看", "让Claude Code和Claude Code看"),
        ("Cloud Code 比 Cloud 好", "Cloud Code 比 Cloud Code 好"),
        ("没有要改的", "没有要改的"),
    ])
    func correctsWholeWords(_ text: String, _ expected: String) {
        let known = rules([("Cod", "QA"), ("克劳德扣的", "Claude Code"), ("Cloud", "Cloud Code")])
        #expect(Corrections.apply(known, to: text) == expected)
    }

    @Test func learnsTheVocabularyWordAroundAChange() {
        #expect(Corrections.learnable(from: "打开那个想法看看", to: "打开那个向法看看", vocabulary: ["向法"]) == rules([("想法", "向法")]))
        #expect(Corrections.learnable(from: "我用小红署发", to: "我用小红书发", vocabulary: ["小红书"]) == rules([("小红署", "小红书")]))
    }

    @Test(arguments: [
        // Chinese words that only seem to be there, because two others meet.
        ("我们下周在线", "我们下周上线"),
        ("我现在线下见他", "我现在线下见他"),
        ("现在见面", "现在见面"),
        ("展开会议纪要", "展开会议纪要"),
        ("可以经过这里", "可以经过这里"),
        ("我以经做完了", "我已经做完了"),
        ("人群很多", "人群很多"),
        ("用群来写", "用Qwen来写"),
        // Names the tokenizer takes apart in odd places.
        ("前端用瑞艾克特写", "前端用React写"),
        ("发到斯莱克里", "发到Slack里"),
        // Part of a longer Latin word.
        ("用 Node.js 写", "用 Node.js 写"),
        ("用 js 写", "用 JavaScript 写"),
        ("cloud-native 和 cloud.google.com", "cloud-native 和 cloud.google.com"),
        ("cloud 和 cloud's 和 a/cloud", "Claude 和 Claude's 和 a/Claude"),
        ("C# 和 C", "C# 和 C++"),
        ("don't ask Don", "don't ask Dawn"),
        ("Window server 和 Windows 和 i Phone 和 AI Phone", "Windows server 和 Windows 和 i Phone 和 AI iPhone"),
        // Two corrections side by side.
        ("用克劳德扣的review", "用Claude Code review"),
    ])
    func leavesOtherWordsAlone(_ text: String, _ expected: String) {
        let known = rules([
            ("在线", "上线"), ("在见", "再见"), ("开会", "聚餐"), ("以经", "已经"), ("群", "Qwen"), ("瑞艾克特", "React"),
            ("斯莱克", "Slack"), ("js", "JavaScript"), ("cloud", "Claude"), ("C", "C++"), ("don", "Dawn"),
            ("Window", "Windows"), ("Phone", "iPhone"), ("克劳德", "Claude"), ("扣的", "Code"),
        ])
        #expect(Corrections.apply(known, to: text) == expected)
    }

    @Test(arguments: [
        ("让 Tony 看一下，Tony 说好", "Tony", "托尼", "让托尼看一下，托尼说好"),
        ("ask Tony now", "Tony", "托尼", "ask 托尼 now"),
        ("让托尼看", "托尼", "Tony", "让 Tony 看"),
        ("Tony Tony", "Tony", "托尼", "托尼托尼"),
        ("Tony", "Tony", "托尼", "托尼"),
        // Already right, with or without the space.
        ("让 QA 团队看一下", "QA", "QA团队", "让 QA 团队看一下"),
        ("让 QA 看一下", "QA", "QA团队", "让 QA团队看一下"),
        ("打开飞书 CLI 看看", "飞书", "飞书CLI", "打开飞书 CLI 看看"),
        // The word itself is written the way the user wrote it.
        ("在 B 站上看", "B 站", "B站", "在 B站上看"),
        ("用 300K 的", "300K", "三百K", "用三百K 的"),
        ("我 100% 同意", "100%", "百分之百", "我百分之百同意"),
    ])
    func spacesAroundTheNewWord(_ text: String, _ heard: String, _ meant: String, _ expected: String) {
        #expect(Corrections.apply(rules([(heard, meant)]), to: text, spacing: true) == expected)
    }

    @Test func noSpacesWithoutTheSetting() {
        #expect(Corrections.apply(rules([("托尼", "Tony")]), to: "让托尼看") == "让Tony看")
        #expect(Corrections.apply(rules([("Tony", "托尼")]), to: "让 Tony 看") == "让托尼看")
        #expect(Corrections.apply(rules([("QA", "QA团队")]), to: "让QA团队看") == "让QA团队看")
    }

    /// The word being edited is one that an older correction put there.
    @Test func editingACorrectedWordCorrectsTheCorrection() {
        let known = rules([("Cod", "QA")]), raw = "Cod 是一种鱼"
        func lesson(_ meant: String, raw: String?) -> [Correction] {
            Corrections.learnable(from: "QA 是一种鱼", to: "\(meant) 是一种鱼", raw: raw, known: known)
        }
        // Taken back.
        #expect(lesson("cod", raw: raw) == rules([("Cod", "Cod")]))
        #expect(Corrections.adding(Correction(heard: "Cod", meant: "Cod"), to: known) == [])
        // Refined.
        #expect(lesson("Code", raw: raw) == rules([("Cod", "Code")]))
        #expect(Corrections.adding(Correction(heard: "Cod", meant: "Code"), to: known) == rules([("Cod", "Code")]))
        // Together with punctuation.
        #expect(lesson("Cod，", raw: raw) == rules([("Cod", "Cod")]))
        #expect(Corrections.learnable(from: "QA，是一种鱼", to: "Cod 是一种鱼", raw: raw, known: known) == rules([("Cod", "Cod")]))
        // The correction is gone by now. QA was still never heard.
        #expect(Corrections.learnable(from: "QA 是一种鱼", to: "Cod 是一种鱼", raw: raw) == [])
        // Heard that way all by itself.
        #expect(lesson("QE", raw: nil) == rules([("QA", "QE")]))
        #expect(lesson("QE", raw: "QA 是一种鱼") == rules([("QA", "QE")]))
        // Part of a longer one.
        func edited(_ before: String, _ after: String, _ raw: String, _ known: [(String, String)]) -> [Correction] {
            Corrections.learnable(from: before, to: after, raw: raw, known: rules(known))
        }
        #expect(edited("让 Claude Cod 看", "让 Claude Code 看", "让克劳德扣的看", [("克劳德扣的", "Claude Cod")]) == rules([("克劳德扣的", "Claude Code")]))
        #expect(edited("让 Claude Code 看", "让 Claude Cowork 看", "让克劳德扣的看", [("扣的", "Code"), ("克劳德扣的", "Claude Code")])
            == rules([("克劳德扣的", "Claude Cowork")]))
        #expect(edited("找张三峰", "找张三丰", "找张三风", [("张三风", "张三峰")]) == rules([("张三风", "张三丰")]))
        // The one that was wrong, when two lead to the same word.
        #expect(edited("用 Claude 上传到 Claude storage", "用 Claude 上传到 cloud storage", "用克劳德上传到 cloud storage",
                       [("克劳德", "Claude"), ("cloud", "Claude")]) == rules([("cloud", "cloud")]))
        // Known already.
        #expect(Corrections.learnable(from: "Cod 来了", to: "QA 来了", known: known) == [])
    }

    @Test func correctionsDoNotFeedEachOther() {
        #expect(Corrections.apply(rules([("A组", "B组"), ("B组", "C组")]), to: "A组和B组") == "B组和C组")
        #expect(Corrections.apply(rules([("扣的", "Code"), ("克劳德扣的", "Claude Code")]), to: "克劳德扣的，扣的") == "Claude Code，Code")
        #expect(Corrections.apply([], to: "原样") == "原样")
    }

    @Test func symbolsMeanThemselves() {
        #expect(Corrections.apply(rules([("C++", "Swift")]), to: "C 和 C++ 和 C++。") == "C 和 Swift 和 Swift。")
        #expect(Corrections.apply(rules([("a.b", "$1\\")]), to: "a.b 和 axb") == "$1\\ 和 axb")
        #expect(Corrections.apply(rules([("？", "！")]), to: "真的？") == "真的？")
        #expect(Corrections.apply(rules([("A", "B")]), to: "a\u{301} 和 a") == "a\u{301} 和 B")
    }

    @Test func aNewerCorrectionWins() {
        var known = Corrections.adding(Correction(heard: "Cod", meant: "QA"), to: [])
        known = Corrections.adding(Correction(heard: "cod", meant: "Code"), to: known)
        #expect(known == rules([("cod", "Code")]))
        known = Corrections.adding(Correction(heard: "Code", meant: "QE"), to: known)
        #expect(known == rules([("Code", "QE"), ("cod", "Code")]))
    }
}
