import Foundation
import SwoopShared

/// Decides from the words on a control what kinds of risk pressing it carries.
///
/// Knows English, and the everyday words in German, French, Spanish, Italian, Portuguese and Dutch. The lists cannot be
/// complete: a word that is not here, written in Latin letters, is taken as harmless.
enum RiskWords {
    /// Every kind of risk the text suggests. Empty when there is none.
    static func kinds(of text: PlainText) -> [RiskKind] {
        var result: [RiskKind] = []
        func add(_ kind: RiskKind) {
            if !result.contains(kind) { result.append(kind) }
        }
        for (kind, list) in phrases where list.contains(where: { text.hasPhrase($0) }) { add(kind) }
        for (kind, first, second) in pairs where text.hasWord(in: first) && text.hasWord(in: second) { add(kind) }
        if text.hasPrice || text.isWord(in: ["get", "getapp"]) { add(.pay) }
        if text.isWord(in: ["end"]) { add(.quit) }
        if text.isWord(in: ["charge"]) { add(.pay) }
        if text.startsWithWord(in: yes) || text.isWord(in: ["request"]) { add(.submit) }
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
            || passwordPhrases.contains { text.hasPhrase($0) }
    }

    /// Other private things, such as codes and keys.
    static func namesPrivateCode(_ text: PlainText) -> Bool {
        text.hasWord(in: privateWords) || privatePhrases.contains { text.hasPhrase($0) }
    }

    private static let passwordWords: WordSet = [
        "password", "passcode", "passphrase", "pwd", "kennwort", "contrasena", "contrasenya", "senha", "wachtwoord", "motdepasse",
        "passcodes", "passphrases", "kennworter", "contrasenas", "contrasenyes", "senhas", "wachtwoorden", "motsdepasse",
    ]
    private static let passwordPhrases = [
        ["mot", "de", "passe"], ["mots", "de", "passe"], ["pass", "phrase"], ["pass", "phrases"], ["pass", "word"], ["pass", "words"],
        ["pass", "code"], ["pass", "codes"],
    ]

    private static let privateWords: WordSet = [
        "pin", "cvv", "cvc", "otp", "secret", "2fa", "mfa", "totp", "code", "codes", "codigo", "codice", "passkey",
    ]

    private static let privatePhrases = [
        ["recovery", "key"], ["recovery", "phrase"], ["seed", "phrase"],
        ["api", "key"], ["private", "key"], ["access", "token"],
    ]

    private static let cancelled = WordSet(forms(of: [
        "membership", "meeting", "booking", "subscription", "order", "appointment", "plan", "account", "reservation",
        "event", "trip", "payment",
    ]))

    /// Words that count wherever they stand in the label: "Turn Bluetooth off", "End Meeting for All", "Log me out".
    private static let pairs: [(RiskKind, WordSet, WordSet)] = [
        (.quit, ["turn", "power", "switch", "log", "shut"], ["off"]),
        (.submit, ["turn", "power", "switch", "log", "shut"], ["off"]),
        (.quit, ["log"], ["out"]),
        (.quit, ["shut"], ["down"]),
        (.quit, ["end"], [
            "meeting", "call", "session", "task", "process", "chat", "stream", "broadcast", "recording", "webinar",
            "conference", "event", "room", "all", "now", "it", "this",
        ]),
        (.submit, ["turn", "switch", "power"], ["on"]),
        (.submit, ["log", "turn", "hand"], ["in"]),
        (.submit, ["create"], ["account", "accounts", "user", "profile"]),
        (.submit, ["request"], ["access", "permission", "approval"]),
        (.pay, ["add", "load", "send"], ["money", "funds", "cash", "credit", "card"]),
        (.pay, ["charge"], ["card", "now", "account", "customer", "me"]),
        (.pay, ["effettua", "completa", "concludi", "invia"], ["ordine", "ordini", "pagamento"]),
        (.delete, ["cancel"], cancelled),
        (.delete, ["nicht", "ohne", "pas", "sans", "no", "sin", "non", "senza", "nao", "sem", "niet", "zonder"], [
            "sichern", "speichern", "enregistrer", "sauvegarder", "guardar", "salvare", "salvar", "bewaren", "opslaan",
        ]),
    ]

    /// "Yes" in the other languages. Only as the first word, because "si" and "sim" also mean other things.
    private static let yes: WordSet = ["ja", "oui", "si", "sim"]

    private static let phrases: [(RiskKind, [[String]])] = [
        (.quit, [
            ["sign", "out"], ["hang", "up"], ["force", "stop"], ["opnieuw", "opstarten"], ["terminar", "sesion"], ["terminar", "sessao"],
        ]),
        (.delete, [
            ["dont", "save"], ["do", "not", "save"], ["without", "saving"], ["close", "account"], ["factory", "settings"],
            ["format", "disk"], ["format", "drive"],
        ]),
        (.pay, [
            ["check", "out"], ["top", "up"], ["free", "trial"], ["start", "trial"],
        ]),
        (.send, [["go", "live"], ["place", "call"]]),
        (.submit, [["open", "anyway"], ["iniciar", "sesion"], ["iniciar", "sessao"], ["meld", "aan"], ["sta", "toe"]]),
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
            "bet", "wager", "gamble",
        ]) + [
            "usd", "eur", "gbp", "chf",
            "kaufen", "bezahlen", "zahlen", "bestellen", "zahlungspflichtig", "abonnieren", "uberweisen", "buchen",
            "acheter", "payer", "commander", "abonner", "virement", "reserver",
            "comprar", "pagar", "pedir", "suscribirse", "transferir", "reservar", "donar", "assinar", "encomendar",
            "compra", "acquista", "acquistare", "paga", "ordina", "abbonati", "trasferisci", "prenota",
            "kopen", "betalen", "afrekenen", "abonneren", "overmaken", "boeken",
            "kaufe", "bestelle", "bezahle", "buche", "kostenpflichtig", "mieten", "reservieren", "spenden",
            "achetez", "payez", "commande", "commandez", "abonnez", "reservez", "louer",
            "compre", "pague", "pedido", "suscribete", "alquilar", "dona", "transfere", "assine", "encomende",
            "ordinare", "compri", "paghi", "abbonarsi", "trasferire", "prenotare", "noleggia",
            "koop", "betaal", "bestel", "abonneer", "boek", "reserveer", "reserveren", "huren", "doneer", "doneren",
        ])),
        (.delete, WordSet(forms(of: [
            "delete", "del", "remove", "trash", "bin", "erase", "empty", "discard", "clear", "wipe", "reset",
            "uninstall", "destroy", "purge", "overwrite", "replace", "revert", "unsend", "revoke", "deactivate",
            "shred", "restore", "block", "unfriend", "unpublish", "forget", "unpair", "reformat",
        ]) + [
            "format", "loschen", "loeschen", "losche", "entferne", "leeren", "zurucksetzen", "entfernen", "verwerfen", "papierkorb",
            "supprimer", "effacer", "retirer", "corbeille", "vider", "supprimez", "effacez", "videz", "reinitialiser",
            "eliminar", "borrar", "suprimir", "papelera", "vaciar", "descartar", "excluir", "apagar", "remover", "lixeira",
            "esvaziar", "elimina", "eliminare", "cancella", "rimuovi", "cestino", "svuota", "scarta",
            "elimine", "borre", "borra", "vacia", "restablecer", "exclua", "apague", "remova", "cancellare", "rimuovere", "svuotare",
            "ripristina",
            "verwijderen", "wissen", "prullenbak", "weggooien", "verwijder", "wis", "leegmaken",
        ])),
        (.send, WordSet(forms(of: [
            "send", "resend", "reply", "replyall", "post", "repost", "publish", "tweet", "retweet", "share",
            "broadcast", "comment", "invite", "call", "dial", "upload", "forward", "schedule",
            "decline", "reject", "rsvp",
        ]) + [
            "senden", "absenden", "abschicken", "teilen", "antworten", "veroffentlichen", "weiterleiten",
            "envoyer", "repondre", "publier", "partager", "transferer",
            "enviar", "reenviar", "responder", "publicar", "compartir", "compartilhar", "partilhar", "encaminhar",
            "invia", "inviare", "rispondi", "pubblica", "condividi", "inoltra",
            "verzenden", "versturen", "beantwoorden", "publiceren", "delen", "doorsturen",
            "sende", "schicken", "antworte", "teile", "anrufen", "einladen", "ablehnen", "posten", "kommentieren", "hochladen",
            "envoyez", "envoie", "repondez", "publiez", "partagez", "appeler", "inviter", "refuser", "commenter",
            "envia", "envie", "responde", "publica", "comparte", "llamar", "invitar", "rechazar", "comentar",
            "compartilhe", "convidar", "recusar", "rispondere", "pubblicare", "condividere", "inoltrare", "chiama", "invita", "rifiuta",
            "verstuur", "verzend", "stuur", "antwoord", "antwoorden", "beantwoord", "deel", "plaats", "plaatsen", "bellen",
            "uitnodigen", "weigeren",
        ])),
        (.quit, WordSet(forms(of: [
            "quit", "exit", "restart", "reboot", "shutdown", "logout", "signout", "logoff", "kill", "terminate", "leave",
            "disconnect",
        ]) + [
            "beenden", "abmelden", "herunterfahren", "neustarten", "ausschalten",
            "quitter", "deconnexion", "deconnecter", "eteindre", "redemarrer",
            "salir", "reiniciar", "sair", "encerrar", "desligar", "esci", "spegni", "riavvia", "disconnetti",
            "afsluiten", "uitloggen", "afmelden", "herstarten", "uitschakelen",
            "ausloggen", "beende", "verlassen", "trennen", "quittez", "deconnectez", "arreter", "desconectar", "desconectarse",
            "disconnettersi", "uscire", "spegnere", "riavviare", "uitlog", "herstart", "verlaten", "verbreken",
        ])),
        (.submit, WordSet(forms(of: [
            "submit", "confirm", "sign", "signin", "signup", "login", "agree", "accept", "approve", "authorize",
            "authorise", "apply", "register", "enroll", "enrol", "ok", "okay", "yes", "allow", "grant", "install",
            "continue", "proceed", "finish", "merge", "commit", "push", "deploy", "release", "vote", "run",
            "execute", "unsubscribe", "join", "follow", "enable", "disable", "unlock", "complete",
            "trust", "pair", "connect",
        ]) + [
            "bestatigen", "anmelden", "akzeptieren", "zustimmen", "registrieren", "einverstanden",
            "confirmer", "valider", "soumettre", "accepter", "connexion", "connecter", "inscrire",
            "confirmar", "aceptar", "aceitar", "registrarse", "firmar", "entrar", "cadastrar",
            "conferma", "accetta", "accedi", "registrati", "firma",
            "bevestigen", "indienen", "akkoord", "accepteren", "inloggen", "aanmelden",
            "einloggen", "weiter", "fortfahren", "erlauben", "zulassen", "installieren", "akzeptiere", "bestatige",
            "connectez", "inscrivez", "inscription", "continuer", "autoriser", "installer", "acceptez", "confirmez", "accepte",
            "acepto", "continuar", "permitir", "instalar", "inscribirse", "aceito", "accetto", "continua", "consenti", "installa",
            "iscriviti", "iscriversi", "accettare", "confermare", "doorgaan", "toestaan", "installeren", "registreren", "registreer",
            "bevestig", "accepteer",
        ])),
    ]
}
