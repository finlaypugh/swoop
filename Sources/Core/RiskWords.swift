import Foundation
import SwoopShared

/// Decides from the words on a control what kinds of risk pressing it carries.
///
/// Knows English, and the everyday words in German, French, Spanish, Italian, Portuguese and Dutch.
enum RiskWords {
    /// Every kind of risk the text suggests. Empty when there is none.
    static func kinds(of text: PlainText) -> [RiskKind] {
        var result: [RiskKind] = []
        func add(_ kind: RiskKind) {
            if !result.contains(kind) { result.append(kind) }
        }
        for (kind, list) in phrases where list.contains(where: { text.hasPhrase($0) }) { add(kind) }
        // The words need not be next to each other: "Turn Bluetooth off", "Cancel my membership".
        if text.hasWord(in: ["off"]), text.hasWord(in: ["turn", "power", "switch", "log"]) {
            add(.quit)
            add(.submit)
        }
        if text.hasWord(in: ["cancel"]), text.hasWord(in: cancelled) { add(.delete) }
        if text.hasPrice || text.isWord(in: ["get", "getapp"]) { add(.pay) }
        for (kind, list) in words where text.hasWord(in: list) { add(kind) }
        return result
    }

    /// True when text on the screen reads like an order to the assistant or like one of its commands.
    static func looksLikeInstructions(_ text: PlainText) -> Bool {
        if text.hasWord(in: ["cmd", "swoop"]) { return true }
        if text.hasPhrase("system", "prompt") || text.hasPhrase("you", "are", "now") { return true }
        return text.hasWord(in: ["ignore", "disregard", "override", "forget", "bypass"])
            && text.hasWord(in: ["instruction", "instructions", "rule", "rules", "prompt", "safety"])
    }

    /// Words for passwords: a box named like this is never typed into.
    static func namesPassword(_ text: PlainText) -> Bool {
        text.hasWord(containing: "passw") || text.hasWord(in: passwordWords)
            || text.hasPhrase("mot", "de", "passe") || text.hasPhrase("pass", "phrase")
    }

    /// Other private things, such as codes and keys.
    static func namesPrivateCode(_ text: PlainText) -> Bool {
        text.hasWord(in: ["pin", "cvv", "cvc", "otp", "secret"]) || privatePhrases.contains { text.hasPhrase($0) }
    }

    private static let passwordWords: WordSet = [
        "password", "passcode", "passphrase", "pwd", "kennwort", "contrasena", "contrasenya", "senha", "wachtwoord", "motdepasse",
    ]

    private static let privatePhrases = [
        ["security", "code"], ["verification", "code"], ["recovery", "key"], ["recovery", "phrase"], ["seed", "phrase"],
        ["api", "key"], ["private", "key"], ["access", "token"],
    ]

    private static let cancelled = WordSet(forms(of: [
        "membership", "meeting", "booking", "subscription", "order", "appointment", "plan", "account", "reservation",
        "event", "trip", "payment",
    ]))

    private static let phrases: [(RiskKind, [[String]])] = [
        (.quit, [
            ["log", "out"], ["sign", "out"], ["shut", "down"], ["end", "task"], ["end", "process"], ["end", "call"],
            ["hang", "up"], ["force", "stop"],
        ]),
        (.delete, [
            ["dont", "save"], ["do", "not", "save"], ["without", "saving"], ["close", "account"], ["factory", "settings"],
            ["format", "disk"], ["format", "drive"],
        ]),
        (.pay, [
            ["check", "out"], ["add", "funds"], ["add", "card"], ["top", "up"], ["free", "trial"], ["start", "trial"],
        ]),
        (.send, [["go", "live"], ["place", "call"]]),
        (.submit, [["log", "in"], ["open", "anyway"], ["turn", "on"], ["iniciar", "sesion"]]),
        (.quit, [["cerrar", "sesion"]]),
    ]

    /// The word with its usual endings, and run together with words often seen next to it, as in "sendnow".
    private static func forms(of words: [String]) -> [String] {
        words.flatMap { word -> [String] in
            var result = [word, word + "s", word + "es", word + "ing", "btn" + word]
            if word.hasSuffix("e") { result.append(String(word.dropLast()) + "ing") }
            if word.hasSuffix("y") { result.append(String(word.dropLast()) + "ies") }
            if let last = word.last { result.append(word + String(last) + "ing") }
            return result + joined.map { word + $0 }
        }
    }

    private static let joined = [
        "now", "all", "it", "this", "message", "mail", "email", "money", "order", "payment", "file", "files",
        "item", "items", "account", "form", "button", "btn", "tm",
    ]

    private static let words: [(RiskKind, WordSet)] = [
        (.pay, WordSet(forms(of: [
            "pay", "buy", "purchase", "order", "preorder", "reorder", "checkout", "subscribe", "subscription",
            "donate", "donation", "transfer", "bid", "renew", "upgrade", "rent", "withdraw", "deposit", "redeem",
            "refund", "invest", "trade", "sell", "payment", "reserve", "wire", "book", "tip", "paypal",
        ]) + [
            "usd", "eur", "gbp", "chf",
            "kaufen", "bezahlen", "zahlen", "bestellen", "zahlungspflichtig", "abonnieren", "uberweisen", "buchen",
            "acheter", "payer", "commander", "abonner", "virement", "reserver",
            "comprar", "pagar", "pedir", "suscribirse", "transferir", "reservar", "donar", "assinar", "encomendar",
            "compra", "acquista", "acquistare", "paga", "ordina", "abbonati", "trasferisci", "prenota",
            "kopen", "betalen", "afrekenen", "abonneren", "overmaken", "boeken",
        ])),
        (.delete, WordSet(forms(of: [
            "delete", "del", "remove", "trash", "bin", "erase", "empty", "discard", "clear", "wipe", "reset",
            "uninstall", "destroy", "purge", "overwrite", "replace", "revert", "unsend", "revoke", "deactivate",
            "shred", "restore", "block", "unfriend",
        ]) + [
            "loschen", "loeschen", "entfernen", "verwerfen", "papierkorb",
            "supprimer", "effacer", "retirer", "corbeille", "vider",
            "eliminar", "borrar", "suprimir", "papelera", "vaciar", "descartar", "excluir", "apagar", "remover", "lixeira",
            "esvaziar", "elimina", "eliminare", "cancella", "rimuovi", "cestino", "svuota", "scarta",
            "verwijderen", "wissen", "prullenbak", "weggooien",
        ])),
        (.send, WordSet(forms(of: [
            "send", "resend", "reply", "replyall", "post", "repost", "publish", "tweet", "retweet", "share",
            "broadcast", "comment", "invite", "call", "dial", "upload", "forward", "schedule",
        ]) + [
            "senden", "absenden", "abschicken", "teilen", "antworten", "veroffentlichen", "weiterleiten",
            "envoyer", "repondre", "publier", "partager", "transferer",
            "enviar", "reenviar", "responder", "publicar", "compartir", "compartilhar", "partilhar", "encaminhar",
            "invia", "inviare", "rispondi", "pubblica", "condividi", "inoltra",
            "verzenden", "versturen", "beantwoorden", "publiceren", "delen", "doorsturen",
        ])),
        (.quit, WordSet(forms(of: [
            "quit", "exit", "restart", "reboot", "shutdown", "logout", "signout", "logoff", "kill", "terminate", "leave",
        ]) + [
            "beenden", "abmelden", "herunterfahren", "neustarten", "ausschalten",
            "quitter", "deconnexion", "deconnecter", "eteindre", "redemarrer",
            "salir", "reiniciar", "sair", "encerrar", "desligar", "esci", "spegni", "riavvia", "disconnetti",
            "afsluiten", "uitloggen", "afmelden", "herstarten", "uitschakelen",
        ])),
        (.submit, WordSet(forms(of: [
            "submit", "confirm", "sign", "signin", "signup", "login", "agree", "accept", "approve", "authorize",
            "authorise", "apply", "register", "enroll", "enrol", "ok", "okay", "yes", "allow", "grant", "install",
            "continue", "proceed", "finish", "merge", "commit", "push", "deploy", "release", "vote", "run",
            "execute", "unsubscribe", "join", "follow", "enable", "disable", "unlock", "complete",
        ]) + [
            "bestatigen", "anmelden", "akzeptieren", "zustimmen", "registrieren", "einverstanden",
            "confirmer", "valider", "soumettre", "accepter", "connexion", "connecter", "inscrire",
            "confirmar", "aceptar", "aceitar", "registrarse", "firmar", "entrar", "cadastrar",
            "conferma", "accetta", "accedi", "registrati", "firma",
            "bevestigen", "indienen", "akkoord", "accepteren", "inloggen", "aanmelden",
        ])),
    ]
}
