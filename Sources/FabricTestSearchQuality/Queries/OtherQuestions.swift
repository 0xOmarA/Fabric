/// Names, identifiers, numbers, other scripts and single letters.
enum OtherQuestions {
    /// Every such question.
    static func all() -> [QueryDraft] {
        names() + identifiers() + numbers() + languages() + singleLetters()
    }

    /// A planted message in the `index`th frequent conversation from the `index`th writer.
    private static func frequent(_ index: Int, age: Int, _ text: String, _ grade: Grade?) -> PlantedMessage {
        PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index), age: age, text, grade)
    }

    /// A planted message in the `index`th medium conversation.
    private static func medium(_ index: Int, age: Int, _ text: String, _ grade: Grade?) -> PlantedMessage {
        PlantedMessage(QueryBook.cycle(QueryBook.medium, index), QueryBook.cycle(QueryBook.writers, index + 4), age: age, text, grade)
    }

    // MARK: Names

    /// Names as typed, each with messages: a name nearly the same is another person, never this one (M9).
    private static func names() -> [QueryDraft] {
        [
            QueryDraft(.name, "Sara", [
                frequent(0, age: 12, "Sara will run the planning session on thursday", .answer),
                medium(0, age: 90, "ask Sara Lopez about the supplier list", .about),
                frequent(1, age: 2, "Sarah is out today, Sarah Lopez from finance", .wordBeginning),
            ]),
            QueryDraft(.name, "Sarah Lopez", [
                frequent(2, age: 15, "Sarah Lopez cleared the expenses", .answer),
                medium(1, age: 70, "Lopez said the numbers look fine, Sarah agreed", .about),
                frequent(3, age: 1, "Sara Lopez is joining the call", nil),
            ]),
            QueryDraft(.name, "Jon", [
                frequent(4, age: 8, "Jon has the code for the lab", .answer),
                medium(2, age: 3, "Jonathan from the agency called back", .wordBeginning),
                medium(3, age: 2, "John said he would come later", nil),
            ]),
            QueryDraft(.name, "John Berg", [
                frequent(5, age: 20, "John Berg owns the hiring plan now", .answer),
                medium(4, age: 1, "Jon Berg is in the office tomorrow", nil),
            ]),
            QueryDraft(.name, "Ana", [
                frequent(6, age: 11, "Ana is presenting the q3 numbers", .answer),
                medium(5, age: 2, "the analytics team wants a call", .wordBeginning),
                medium(6, age: 1, "someone left a banana on my desk", .insideWord),
            ]),
            QueryDraft(.name, "Anna Costa", [
                frequent(0, age: 30, "Anna Costa is the new design lead", .answer),
                medium(7, age: 3, "Ana Costa sent the invite", nil),
            ]),
            QueryDraft(.name, "Li Wei", [
                frequent(1, age: 16, "Li Wei is reviewing the contract today", .answer),
                medium(8, age: 4, "Wei Li and the Li family office called", .mentions),
            ]),
            QueryDraft(.name, "Daniel Kim", [
                frequent(2, age: 6, "Daniel Kim from platform will help with the migration", .answer),
                medium(9, age: 50, "the other Daniel Kim is in sales", .about),
            ]),
            QueryDraft(.name, "Mohammed", [
                frequent(3, age: 9, "Mohammed is leading the customer visit", .answer),
                medium(10, age: 2, "Muhammad has the slides", nil),
            ]),
            QueryDraft(.name, "Muhammad Haddad", [
                frequent(4, age: 14, "Muhammad Haddad joins the board call", .answer),
                medium(0, age: 1, "Mohammed Haddad sent his regrets", nil),
            ]),
            QueryDraft(.name, "Kim", [
                frequent(5, age: 5, "Kim cleared the copy", .answer),
                medium(1, age: 1, "the Kimball group letter arrived late", .wordBeginning),
            ]),
            QueryDraft(.name, "Wei", [
                frequent(6, age: 7, "Wei will cover the late shift", .answer),
                medium(2, age: 2, "the weight of the new laptops is fine", .wordBeginning),
                medium(3, age: 1, "that was a weird call", .wordBeginning),
            ]),
        ]
    }

    // MARK: Identifiers

    /// Identifiers with the message that is the answer, an older one about it, and traps: a different identifier that
    /// starts the same, one that holds it inside, and spellings that M9 and M10 decide.
    private static func identifiers() -> [QueryDraft] {
        let items: [(typed: String, about: String, traps: [(String, Grade)])] = [
            ("retry_backoff_ms", "is retry_backoff_ms still 200?", [("old_retry_backoff_ms is gone now", .insideWord)]),
            ("PR-4127", "who is on PR-4127?", [
                ("PR-41270 is a different change", .wordBeginning), ("pr_4127 also fixes the flaky test", .about),
                ("PR4127 in the old tracker is unrelated", .outsideQuery),
            ]),
            ("ENG-5530", "ENG-5530 is blocked", [("ENG-55301 was closed as a duplicate", .wordBeginning)]),
            ("src/payments/ledger_export.go", "src/payments/ledger_export.go has no tests", [
                ("src/payments/ledger_export.go.bak should be deleted", .wordBeginning),
            ]),
            ("https://status.example.com/incidents/8812", "https://status.example.com/incidents/8812 is resolved", [
                ("https://status.example.com/incidents/88120 is a different one", .wordBeginning),
            ]),
            ("feature_flag_v2", "feature_flag_v2 is on in staging", [("feature_flag_v21 does not exist", .wordBeginning)]),
            ("max_conn_pool_size", "who changed max_conn_pool_size?", [("old_max_conn_pool_size can go", .insideWord)]),
            ("x-request-id", "x-request-id is missing in the edge traces", [("the x-request-identifier header is new", .wordBeginning)]),
            ("config/prod/routes.yaml", "config/prod/routes.yaml needs a review", []),
            ("CVE-2025-31337", "is CVE-2025-31337 fixed everywhere?", [("CVE-2025-313370 is not real", .wordBeginning)]),
            ("SRE-2210", "SRE-2210 got a new owner", [("SRE-22100 is next quarter", .wordBeginning)]),
            ("docker-compose.override.yml", "docker-compose.override.yml is gitignored", []),
            ("INC-20931", "INC-20931 retro is on friday", [("INC-209310 never happened", .wordBeginning)]),
            ("ledger.reconcile_daily", "ledger.reconcile_daily failed again", [("ledger.reconcile_daily_v0 is the old job", .wordBeginning)]),
        ]
        return items.enumerated().map { index, item in
            var messages = [
                frequent(index, age: 10 + index, "the fix is \(item.typed), merge it before the freeze", .answer),
                medium(index, age: 60 + index, item.about, .about),
            ]
            for (offset, trap) in item.traps.enumerated() {
                messages.append(frequent(index + offset + 1, age: 1 + offset, trap.0, trap.1))
            }
            return QueryDraft(.identifier, item.typed, words: [item.typed], messages)
        }
    }

    // MARK: Numbers

    /// Numbers: the answer, the number written another way (M3), a longer number that starts the same, one that holds
    /// it inside.
    private static func numbers() -> [QueryDraft] {
        let items: [(typed: String, other: String?, beginning: String?, inside: String?)] = [
            ("18,400", "18400", "18,4000", "118,400"), ("4.2.1", nil, "4.2.10", "14.2.1"), ("99.95", nil, "99.955", "199.95"),
            ("12,750", "12750", nil, "112,750"), ("0.875", nil, "0.8751", nil), ("48213", nil, "482130", "148213"),
            ("3.14", nil, "3.141", "13.14"), ("2,048", "2048", "2,0480", nil), ("4.12.0", nil, "4.12.01", nil), ("73.6", nil, "73.65", "173.6"),
        ]
        return items.enumerated().map { index, item in
            var messages = [
                frequent(index, age: 14 + index, "final figure for the quarter is \(item.typed), confirmed by finance", .answer)
            ]
            if let other = item.other {
                messages.append(medium(index, age: 50 + index, "the dashboard rounds it to \(other) for now", .about))
            }
            if let beginning = item.beginning {
                messages.append(frequent(index + 1, age: 2, "no, that one was \(beginning)", .wordBeginning))
            }
            if let inside = item.inside {
                messages.append(frequent(index + 2, age: 1, "the old sheet said \(inside)", .insideWord))
            }
            return QueryDraft(.number, item.typed, words: [item.typed], messages)
        }
    }

    // MARK: Other scripts

    /// Questions in German, French, Spanish, Arabic, Chinese and Japanese, typed without accents where the word has
    /// them (M18); another form of the word is "mentions" where the spec leaves inflection data to the engine (M12, M14),
    /// and it is the newest message, so an engine that lists newest first misses the answer.
    private static func languages() -> [QueryDraft] {
        let items: [(QueryClass, String, String, String, String?, String)] = [
            (.german, "Rechnung", "Die Rechnung für den Server ist da, bitte prüfen.", "Wo liegt die Rechnung vom März?", "Rechnungen bitte bis Freitag einreichen.", "berlin-office"),
            (.german, "Lieferung", "Die Lieferung der Monitore kommt am Dienstag.", "Lieferung verspätet sich wohl.", "Alle Lieferungen gehen an den Empfang.", "berlin-office"),
            (.german, "kundigung", "Die Kündigung des alten Vertrags ist raus.", "Ist die Kündigung bestätigt?", nil, "berlin-office"),
            (.german, "Urlaubsantrag", "Mein Urlaubsantrag für August ist eingereicht.", "Urlaubsantrag bitte im Portal stellen.", "Zwei Urlaubsanträge sind noch offen.", "berlin-office"),
            (.french, "facture", "La facture du fournisseur est arrivée, je la valide.", "Où est la facture de mars ?", "Les factures partent vendredi.", "paris-office"),
            (.french, "livraison", "La livraison des écrans arrive mardi.", "La livraison a du retard.", "Les livraisons vont à l'accueil.", "paris-office"),
            (.french, "reunion", "La réunion client est déplacée à jeudi.", "Qui prend des notes pendant la réunion ?", "Trop de réunions cette semaine.", "paris-office"),
            (.french, "devis", "Le devis du traiteur est validé.", "On attend encore le devis.", nil, "paris-office"),
            (.spanish, "factura", "La factura del proveedor ya llegó, la reviso.", "¿Dónde está la factura de marzo?", "Las facturas salen el viernes.", "madrid-office"),
            (.spanish, "presupuesto", "El presupuesto de marketing está aprobado.", "¿Alguien tiene el presupuesto de viajes?", "Los presupuestos se cierran en junio.", "madrid-office"),
            (.spanish, "contrasena", "Cambia la contraseña del wifi de invitados.", "La contraseña caduca el lunes.", "Las contraseñas viejas ya no sirven.", "madrid-office"),
            (.spanish, "despliegue", "El despliegue de hoy salió bien.", "¿A qué hora es el despliegue?", "Los despliegues del viernes están prohibidos.", "madrid-office"),
            (.arabic, "فاتورة", "وصلت فاتورة الخادم اليوم", "أين فاتورة شهر مارس؟", "الفاتورة الجديدة جاهزة", "dubai-office"),
            (.arabic, "ميزانية", "تمت الموافقة على ميزانية التسويق", "من لديه ميزانية السفر؟", "الميزانية النهائية في المجلد", "dubai-office"),
            (.arabic, "توظيف", "خطة توظيف الربع القادم جاهزة", "هل بدأ توظيف المهندسين؟", "التوظيف متوقف حتى يناير", "dubai-office"),
            (.arabic, "ترقية", "ترقية الخوادم تمت بنجاح", "متى ترقية النظام؟", "الترقية القادمة في مارس", "dubai-office"),
            (.chinese, "发票", "服务器的发票已经到了，请确认。", "三月的发票在哪里？", nil, "shanghai-office"),
            (.chinese, "预算", "市场部的预算已经批准了。", "谁有差旅预算的表格？", nil, "shanghai-office"),
            (.chinese, "上线", "新版本今天下午上线。", "什么时候上线？", nil, "shanghai-office"),
            (.chinese, "合同", "供应商的合同已经签了。", "合同在法务那里。", nil, "shanghai-office"),
            (.japanese, "請求書", "サーバーの請求書が届きました。", "三月の請求書はどこですか？", nil, "tokyo-office"),
            (.japanese, "議事録", "昨日の会議の議事録を共有しました。", "議事録は誰が書きますか？", nil, "tokyo-office"),
            (.japanese, "見積もり", "ケータリングの見積もりが承認されました。", "見積もりはまだですか？", nil, "tokyo-office"),
            (.japanese, "予算", "マーケティングの予算が承認されました。", "出張の予算表は誰が持っていますか？", nil, "tokyo-office"),
        ]
        return items.enumerated().map { index, item in
            let (queryClass, typed, answer, about, mentions, office) = item
            var messages = [
                PlantedMessage(office, QueryBook.cycle(QueryBook.writers, index), age: 6 + index, answer, .answer),
                PlantedMessage(office, QueryBook.cycle(QueryBook.writers, index + 3), age: 80 + index, about, .about),
            ]
            if let mentions {
                messages.append(PlantedMessage(office, QueryBook.cycle(QueryBook.writers, index + 5), age: 2, mentions, .mentions))
            }
            if queryClass == .chinese {
                messages.append(PlantedMessage(office, QueryBook.cycle(QueryBook.writers, index + 6), age: 1,
                    "\(typed.prefix(1))了一个通知，\(typed.suffix(1))也有", nil))
            }
            return QueryDraft(queryClass, typed, words: [typed], messages)
        }
    }

    // MARK: Single letters

    /// Every letter and digit (M24), judged by the hard rules.
    private static func singleLetters() -> [QueryDraft] {
        (Array("abcdefghijklmnopqrstuvwxyz") + Array("0123456789")).map { QueryDraft(.singleLetter, String($0), []) }
    }
}
