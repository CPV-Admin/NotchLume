import Foundation

/// Tradução local (sem rede nem quota) das frases mais comuns das transportadoras.
/// Procura por padrões, do mais específico para o mais geral; o que não reconhece fica como veio.
enum TrackingTranslator {
    private static let rules: [(pattern: String, pt: String)] = [
        // Entrega
        (#"delivered to (the )?(parcel ?locker|pick ?up point|locker)"#, "Entregue no cacifo / ponto de recolha"),
        (#"delivered to (the )?(neighbou?r)"#, "Entregue a um vizinho"),
        (#"(successfully )?delivered|delivery (completed|successful)|signed for"#, "Entregue"),
        (#"out for delivery|with (the )?(courier|driver) for delivery|on vehicle for delivery"#, "Saiu para entrega"),
        (#"(available|ready) for (pick ?up|collection)|arrived at (the )?(pick ?up|collection) point"#, "Disponível para levantamento"),
        (#"delivery (attempt(ed)?|failed|unsuccessful)|unable to deliver|attempted delivery"#, "Tentativa de entrega falhada"),
        (#"returned to (the )?(sender|shipper)|return(ing)? to sender"#, "Devolvida ao remetente"),
        // Alfândega
        (#"customs clearance (completed|finished|released)|released (from|by) customs|cleared customs|clearance complete"#, "Desalfandegada"),
        (#"(held|detained|pending) (in|at|by) customs|customs (hold|inspection|exception)"#, "Retida na alfândega"),
        (#"customs|clearance"#, "Na alfândega"),
        // Voos
        (#"(arrived|arrival) (at|in) (the )?destination (country|airport)|arrived in destination"#, "Chegou ao país de destino"),
        (#"(departed|departure|left) (from )?(the )?(origin )?(airport|country of origin)|flight (departed|took off)"#, "Partiu de avião"),
        (#"(arrived|arrival) (at|in) (the )?(transit )?airport|flight (arrived|landed)"#, "Chegou ao aeroporto"),
        (#"handed over to (the )?airline|delivered to (the )?airline|(waiting|awaiting) (for )?(the )?flight"#, "Entregue à companhia aérea"),
        (#"export"#, "Em exportação"),
        (#"import"#, "Em importação"),
        // Armazéns e trânsito
        (#"(arrived|arrival|received) (at|in) .{0,30}(facility|station|depot|hub|cent(er|re)|warehouse|post office|office)"#, "Chegou a um centro de distribuição"),
        (#"(departed|departure|left|dispatched) (from )?.{0,30}(facility|station|depot|hub|cent(er|re)|warehouse|office)"#, "Saiu do centro de distribuição"),
        (#"(processed|sorted|processing) (at|in)|sorting"#, "Em triagem"),
        (#"handed over to (the )?(local|last.?mile|final) (carrier|courier|postal)|transferred to (the )?local carrier|handed over to"#, "Entregue à transportadora local"),
        (#"in transit|on (its|the) way|forwarded|dispatched|shipped"#, "A caminho"),
        // Recolha e registo
        (#"picked up|pickup (completed|successful)|collected|received by (the )?carrier|accepted (by|at)|acceptance"#, "Recolhida pela transportadora"),
        (#"(arrived|received) (at|in) (the )?(origin |sender'?s? )?warehouse|warehouse (received|inbound)"#, "Chegou ao armazém de origem"),
        (#"shipment information received|information received|label (created|printed)|electronic (information|notification) (received|submitted)|order (created|information received)|pre-?advice"#, "Informação de envio recebida"),
        // Problemas
        (#"delay(ed)?"#, "Atrasada"),
        (#"(address|addressee) (incorrect|unknown|incomplete)|incorrect address"#, "Morada incorreta"),
        (#"exception|problem|issue"#, "Ocorreu um problema"),
    ]

    private static let compiled: [(NSRegularExpression, String)] = rules.compactMap { rule in
        (try? NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive])).map { ($0, rule.pt) }
    }

    /// Devolve a frase em português, ou o texto original se não a reconhecer.
    static func pt(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Já está em português (ou noutra língua com acentos): não mexe.
        if t.range(of: #"[áàâãéêíóôõúçÁÀÂÃÉÊÍÓÔÕÚÇ]"#, options: .regularExpression) != nil { return t }
        let range = NSRange(t.startIndex..., in: t)
        for (re, pt) in compiled where re.firstMatch(in: t, range: range) != nil {
            return pt
        }
        return t
    }
}
