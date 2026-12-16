/// More questions for the kinds four or ten questions cannot judge (2026-11-18): Chinese, Japanese and Spanish to twelve
/// each, numbers to twenty, identifiers to twenty-four. After every earlier question so their ids stay. Each has a trap
/// a lucky engine falls into: for Chinese and Japanese the same characters apart (M20 matches the sequence only), for
/// Spanish a word inside a longer word and the word without its accent both ways (M18), for numbers a longer number
/// and another number holding it, for identifiers a different identifier that starts the same and the M9/M10 joiners.
enum MoreScriptQuestions {
    /// Every added question.
    static func all() -> [QueryDraft] {
        chinese() + japanese() + spanish() + numbers() + identifiers()
    }

    /// A message in `office` from the `index`th writer.
    private static func office(_ office: String, _ index: Int, age: Int, _ text: String, _ grade: Grade?) -> PlantedMessage {
        PlantedMessage(office, QueryBook.cycle(QueryBook.writers, index), age: age, text, grade)
    }

    /// Chinese: the answer holds the sequence, an older message holds it inside a longer run (still a match, M20), the
    /// newest holds the same characters apart (not a match).
    private static func chinese() -> [QueryDraft] {
        let items: [(term: String, answer: String, inRun: String, apart: String)] = [
            ("报销", "这个月的报销已经提交了。", "报销单在财务那里。", "报告已经交了，销售也知道。"),
            ("周报", "本周的周报我写完了。", "上周报表还没更新。", "周一的报告放在共享盘。"),
            ("面试", "下午三点有一个面试。", "面试官名单已经确定。", "见面以后再试一下。"),
            ("机房", "机房的空调修好了。", "新机房地址发给大家了。", "机器搬到二号房间了。"),
            ("年会", "年会定在一月十五号。", "年会节目单需要确认。", "今年开会的次数很多。"),
            ("出差", "我下周去上海出差。", "出差申请已经批了。", "出了一个小差错。"),
            ("绩效", "绩效评估这周开始。", "绩效表格请周五前提交。", "成绩和效率都提高了。"),
            ("排期", "新功能的排期已经定了。", "排期表在项目页面。", "排好以后定期检查。"),
        ]
        return items.enumerated().map { index, item in
            QueryDraft(.chinese, item.term, words: [item.term], [
                office("shanghai-office", index, age: 20 + index, item.answer, .answer),
                office("shanghai-office", index + 3, age: 90 + index, item.inRun, .about),
                office("shanghai-office", index + 5, age: 1, item.apart, .outsideQuery),
            ])
        }
    }

    /// Japanese: as Chinese.
    private static func japanese() -> [QueryDraft] {
        let items: [(term: String, answer: String, inRun: String, apart: String)] = [
            ("経費", "今月の経費を提出しました。", "経費精算のルールが変わりました。", "経験のある人に費用を聞きました。"),
            ("有給", "来週は有給を取ります。", "有給休暇の申請は月末までです。", "有名な給食の話です。"),
            ("稟議", "稟議が通りました。", "稟議書のテンプレートを共有します。", "稟の字と議題の話です。"),
            ("面談", "明日十時に面談があります。", "面談シートを記入してください。", "面白い相談がありました。"),
            ("納品", "納品は金曜日の予定です。", "納品書を送りました。", "納得できる商品です。"),
            ("本番", "本番環境に反映しました。", "本番前のチェックをお願いします。", "本当に番号が違います。"),
            ("障害", "障害は解消しました。", "障害報告をまとめました。", "障子と害虫の話です。"),
            ("研修", "新人研修は四月からです。", "研修資料を更新しました。", "研究の修正版です。"),
        ]
        return items.enumerated().map { index, item in
            QueryDraft(.japanese, item.term, words: [item.term], [
                office("tokyo-office", index, age: 20 + index, item.answer, .answer),
                office("tokyo-office", index + 3, age: 90 + index, item.inRun, .about),
                office("tokyo-office", index + 5, age: 1, item.apart, .outsideQuery),
            ])
        }
    }

    /// Spanish: typed without accents where the word has them (and with, where it has none), the plural older, the
    /// word inside a longer word newest (never a match).
    private static func spanish() -> [QueryDraft] {
        let items: [(typed: String, answer: String, other: String, trap: String, grade: Grade)] = [
            ("nomina", "La nómina de noviembre ya está pagada.", "Las nóminas viejas están en el archivo.", "La denominación del proyecto cambió.", .insideWord),
            ("almacen", "El almacén cierra a las seis.", "Los almacenes de Valencia están llenos.", "Almacenamiento en la nube, otra vez.", .wordBeginning),
            ("envio", "El envío sale mañana temprano.", "Los envíos de marzo llegaron tarde.", "El reenvío del correo falló.", .insideWord),
            ("garantia", "La garantía cubre la pantalla.", "Las garantías vencen en junio.", "La sobregarantía cuesta más.", .insideWord),
            ("pedido", "El pedido de sillas ya llegó.", "Los pedidos pendientes son tres.", "Me he despedido de todos.", .insideWord),
            ("ascenso", "Felicidades por el ascenso, Lucía.", "Los ascensos se anuncian en enero.", "El ascensor está roto otra vez.", .wordBeginning),
            ("tarifa", "La tarifa nueva entra en enero.", "Las tarifas de transporte subieron.", "La sobretarifa no aplica.", .insideWord),
            ("cafetería", "La cafetería abre a las ocho.", "Las cafeterías del barrio cierran pronto.", "Una supercafetería abrió enfrente.", .insideWord),
        ]
        return items.enumerated().map { index, item in
            QueryDraft(.spanish, item.typed, words: [item.typed], [
                office("madrid-office", index, age: 20 + index, item.answer, .answer),
                office("madrid-office", index + 3, age: 60 + index, item.other, .mentions),
                office("madrid-office", index + 5, age: 1, item.trap, item.grade),
            ])
        }
    }

    /// Numbers: the answer, the number written another way (M3), a longer number that starts the same, one holding it.
    private static func numbers() -> [QueryDraft] {
        let items: [(typed: String, other: String?, beginning: String?, inside: String?)] = [
            ("25 000", "25000", "25 0001", "125 000"), ("7'500", "7500", "7'5000", "17'500"), ("0,75", nil, "0,755", "10,75"),
            ("12.5%", nil, "12.55%", "112.5%"), ("2.0.1", nil, "2.0.11", "12.0.1"), ("€1,200", "1200", "€1,2000", nil),
            ("88431", nil, "884310", "188431"), ("6.02", nil, "6.021", "16.02"), ("1,024", "1024", "1,0240", "11,024"),
            ("31.07", nil, "31.071", "131.07"),
        ]
        return items.enumerated().map { index, item in
            var messages = [office("general", index, age: 14 + index, "the agreed figure is \(item.typed), it is in the sheet", .answer)]
            if let other = item.other {
                messages.append(office("finance", index + 2, age: 50 + index, "rounded in the dashboard to \(other)", .about))
            }
            if let beginning = item.beginning {
                messages.append(office("general", index + 3, age: 2, "no, the other line says \(beginning)", .wordBeginning))
            }
            if let inside = item.inside {
                messages.append(office("general", index + 4, age: 1, "an older sheet said \(inside)", .insideWord))
            }
            return QueryDraft(.number, item.typed, words: [item.typed], messages)
        }
    }

    /// Identifiers: joiner variants (M9: the same words with another joiner or a space match), letters and digits
    /// together (M10: no match), camelCase parts (M2), and a longer identifier that starts the same.
    private static func identifiers() -> [QueryDraft] {
        let items: [(typed: String, variants: [String], traps: [(String, Grade)])] = [
            ("OPS-7731", ["ops_7731", "OPS 7731"], [("OPS7731", .outsideQuery), ("OPS-77310", .wordBeginning)]),
            ("SEC-4410", ["sec.4410"], [("SEC4410", .outsideQuery), ("SEC-44101", .wordBeginning)]),
            ("quota_burst_limit", ["quota-burst-limit"], [("quota_burst_limit_v0", .wordBeginning)]),
            ("renderQuillTile", ["render_quill_tile"], [("renderQuillTiles2", .wordBeginning)]),
            ("loadNimbusConfig", ["load-nimbus-config"], [("preloadNimbusConfig", .insideWord)]),
            ("api/v3/orchard", ["api.v3.orchard"], [("api/v3/orchards", .wordBeginning)]),
            ("MIG-0042", ["mig_0042"], [("MIG0042", .outsideQuery)]),
            ("@buildbot", ["buildbot"], [("@buildbots", .wordBeginning)]),
            ("tz.offset_minutes", ["tz offset minutes"], [("tz.offset_minutes2", .wordBeginning)]),
            ("REL-2026-11", ["rel_2026_11"], [("REL-2026-110", .wordBeginning)]),
        ]
        return items.enumerated().map { index, item in
            var messages = [office("engineering", index, age: 10 + index, "the change is \(item.typed), merge it after the freeze", .answer)]
            for (offset, variant) in item.variants.enumerated() {
                messages.append(office("eng-backend", index + offset + 1, age: 40 + index + offset, "same thing as \(variant) in the old notes", .about))
            }
            for (offset, trap) in item.traps.enumerated() {
                messages.append(office("engineering", index + offset + 3, age: 1 + offset, "\(trap.0) is something else", trap.1))
            }
            return QueryDraft(.identifier, item.typed, words: [item.typed], messages)
        }
    }
}
