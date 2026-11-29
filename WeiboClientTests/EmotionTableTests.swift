import UIKit
import Foundation
import Testing
@testable import WeiboClient

/// v1.8e 表情表三层叠加测试（内置兜底 → 磁盘 → 服务端）。
/// 覆盖四块：
/// 1. 内置兜底表 `weilan-emotions-bundled.json` 经生产同路径（Bundle.main +
///    EmotionStore.loadBundledTable）载入，300 词全 https，漏报词 [憧憬]/[馋嘴] 在册；
/// 2. 服务端递归扫描（scanEmotionEntries）：数组-in-data、字典分类、深层嵌套
///    group 都采得到，外星形状解空；非 http(s) URL 拒收、`[词]` 括号剥离、
///    重复词先到先得；
/// 3. 合并语义（merge）：server 覆盖同名键、缺省词存活；
/// 4. fixture 种子正典含 [憧憬]/[馋嘴]（DEBUG 限定）。
///
/// 扫描/合并/种子都是静态纯函数，不动 EmotionStore.shared，无需互染防护。
@Suite(.serialized)
struct EmotionTableTests {

    /// 内联 JSON 串 → JSONValue（fixture 写错直接炸，不让静默空表蒙混）。
    private static func json(_ raw: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
    }

    // MARK: - 内置兜底表（登录无关覆盖）

    /// 生产同路径载入成功、规模在 300 词量级（快照条目几乎静态，给宽区间
    /// 防过度精确耦合），漏报词 [憧憬]/[馋嘴] 与 [允悲]/[doge] 全部在册且 https。
    @Test
    func bundledTableContainsReportedPhrases() throws {
        let table = try #require(EmotionStore.loadBundledTable(), "内置兜底表载入失败")
        #expect(table.count >= 280)
        for phrase in ["憧憬", "馋嘴", "允悲", "doge"] {
            let raw = try #require(table[phrase], "内置表缺词 \(phrase)")
            #expect(raw.hasPrefix("https://"))
            #expect(EmotionStore.normalizedURL(raw) != nil)
        }
    }

    /// v1.8f 扩容（api.weibo.com/2/emotions 官方全量合入，2026-11-28）：
    /// 漏报案词 [流鼻血] 与其同批新表情在册；规模到 375 词量级。
    /// 这批词都是 2022 快照之后才进官方表的，锁死防回退。
    @Test
    func bundledTableCoversPostSnapshotOfficials() throws {
        let table = try #require(EmotionStore.loadBundledTable(), "内置兜底表载入失败")
        #expect(table.count >= 370)
        for phrase in ["流鼻血", "不愧是你", "泪奔", "卡皮巴拉", "奶牛猫", "柯基", "达咩", "震惊"] {
            let raw = try #require(table[phrase], "内置表缺词 \(phrase)")
            #expect(raw.hasPrefix("https://"))
            #expect(EmotionStore.normalizedURL(raw) != nil)
        }
    }

    /// 全表健康度：没有一个空词，所有 URL 都过 http(s) 白名单。
    ///（loadBundledTable 逐条过滤——若某天文件混进坏条目，静默丢弃不炸。）
    @Test
    func bundledTableAllEntriesValid() throws {
        let table = try #require(EmotionStore.loadBundledTable(), "内置兜底表载入失败")
        for (phrase, raw) in table {
            #expect(!phrase.isEmpty)
            #expect(EmotionStore.normalizedURL(raw) != nil)
        }
    }

    // MARK: - 递归扫描（服务端形状加固）

    /// 形态一：data 是数组，元素 object 含 phrase/url（v1.8c 就支持的形状）。
    @Test
    func scanArrayInData() throws {
        let data = try Self.json("""
        [
            { "phrase": "允悲", "url": "https://face.t.sinajs.cn/a.png", "type": "face" },
            { "phrase": "[doge]", "url": "https://face.t.sinajs.cn/b.png" }
        ]
        """)
        let out = EmotionStore.scanEmotionEntries(in: data)
        #expect(out == [
            "允悲": "https://face.t.sinajs.cn/a.png",
            "doge": "https://face.t.sinajs.cn/b.png",
        ])
    }

    /// 形态二：data 是字典，按分类分组成对象套数组（最常见的官方导出形状）。
    @Test
    func scanObjectOfCategories() throws {
        let data = try Self.json("""
        {
            "分类一": {
                "type": "face",
                "list": [
                    { "phrase": "憧憬", "url": "https://face.t.sinajs.cn/c.png" }
                ]
            },
            "分类二": {
                "type": "ani",
                "list": [
                    { "phrase": "馋嘴", "url": "https://face.t.sinajs.cn/d.png" }
                ]
            }
        }
        """)
        let out = EmotionStore.scanEmotionEntries(in: data)
        #expect(out == [
            "憧憬": "https://face.t.sinajs.cn/c.png",
            "馋嘴": "https://face.t.sinajs.cn/d.png",
        ])
    }

    /// 深层嵌套 group：data → wrapper → groups[] → category → items[]，
    /// 任意包装深度都得通吃。
    @Test
    func scanDeeplyNestedGroups() throws {
        let data = try Self.json("""
        {
            "ok": 1,
            "wrapper": {
                "groups": [
                    {
                        "category": { "name": "默认" },
                        "items": [
                            [
                                { "phrase": "跪了", "url": "https://face.t.sinajs.cn/e.png" }
                            ]
                        ]
                    }
                ]
            }
        }
        """)
        let out = EmotionStore.scanEmotionEntries(in: data)
        #expect(out == ["跪了": "https://face.t.sinajs.cn/e.png"])
    }

    /// 外星形状（毫无 phrase/url 键）：解空——生产路径此时记 shape 诊断。
    @Test
    func scanAlienShapeYieldsZero() throws {
        let data = try Self.json("""
        {
            "errno": "-100",
            "errmsg": "链接无效",
            "data": { "html": null, "list": [1, 2, 3] }
        }
        """)
        #expect(EmotionStore.scanEmotionEntries(in: data).isEmpty)
        // 顺带钉住 shape 诊断的形状摘要（递归扫描解空时的取证落点）。
        #expect(EmotionStore.shapeDescription(data).contains("errno:string"))
    }

    /// 键值直挂形状（{"doge": "url"}）：不采——scan 只认 phrase+url 成对
    /// 的 object 节点（递归场景下直挂会误伤一切含 url 键的对象）。
    @Test
    func scanKeyValueShapeNotCollected() throws {
        let data = try Self.json("""
        { "doge": "https://face.t.sinajs.cn/b.png", "允悲": "https://face.t.sinajs.cn/a.png" }
        """)
        #expect(EmotionStore.scanEmotionEntries(in: data).isEmpty)
    }

    /// 非 http(s) URL 拒收；协议相对 //host 正规化后照收；phrase 括号剥离；
    /// 重复词先到先得。
    @Test
    func scanURLPolicyAndDedup() throws {
        let data = try Self.json("""
        [
            { "phrase": "坏1", "url": "ftp://x/a.png" },
            { "phrase": "坏2", "url": "javascript:alert(1)" },
            { "phrase": "坏3", "url": "" },
            { "phrase": "[允悲]", "url": "//face.t.sinajs.cn/first.png" },
            { "phrase": "允悲", "url": "https://face.t.sinajs.cn/second.png" }
        ]
        """)
        let out = EmotionStore.scanEmotionEntries(in: data)
        #expect(out.count == 1)
        // 先到先得：括号形先出现，采的是它（URL 原样存，协议相对不改写）。
        #expect(out["允悲"] == "//face.t.sinajs.cn/first.png")
    }

    // MARK: - 合并语义

    /// server overlay 内置：同名键覆盖、缺省词存活、内置独有词不进 server 也不丢。
    @Test
    func mergeServerOverwritesAndMissingSurvive() {
        let bundled = [
            "憧憬": "https://bundled.example/chongjing.png",
            "允悲": "https://bundled.example/yunbei.png",
        ]
        let server = [
            "允悲": "https://server.example/yunbei-new.png",
            "新词": "https://server.example/new.png",
        ]
        let merged = EmotionStore.merge(bundled, with: server)
        #expect(merged == [
            "憧憬": "https://bundled.example/chongjing.png",
            "允悲": "https://server.example/yunbei-new.png",
            "新词": "https://server.example/new.png",
        ])
    }

    // MARK: - fixture 种子（DEBUG 限定）

    #if DEBUG
    /// fixture 模式种子正典含漏报词 [憧憬]/[馋嘴]，且 [允悲]/[doge] 原样保留
    /// ——模拟器复核时四个词都该出行内图。
    @Test
    func fixtureSeedIncludesReportedPhrases() {
        let phrases = EmotionStore.fixtureSeedEntries().map { $0.0 }
        for phrase in ["憧憬", "馋嘴", "允悲", "doge"] {
            #expect(phrases.contains(phrase))
        }
    }
    #endif
}
