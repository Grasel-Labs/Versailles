import Foundation
import Testing
@testable import VersaillesCore

@Suite("URLPayload full component and nearby-secret checks")
struct URLPayloadFullCheckTests {
    static let commonAddresses: [(address: String, said: String)] = [
        // Google (6)
        ("https://www.google.com/", "abre o Google"),
        ("https://www.google.com/search?q=receita+de+pao", "pesquisa receita de pão"),
        ("https://www.google.com/search?q=tempo+em+curitiba&hl=pt-BR", "tempo em Curitiba"),
        ("https://www.google.com/travel/flights?q=voos+de+Recife+para+Lisboa&hl=pt-BR&curr=BRL", "voo de Recife para Lisboa"),
        ("https://calendar.google.com/calendar/u/0/r/week/2027/3/10", "abre a agenda"),
        ("https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz/edit", "abre o documento"),
        // YouTube (6)
        ("https://www.youtube.com/", "abre o YouTube"),
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "abre o vídeo"),
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s", "abre o vídeo"),
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL1234567890abcdef", "abre a playlist"),
        ("https://youtu.be/dQw4w9WgXcQ", "abre o vídeo"),
        ("https://www.youtube.com/results?search_query=como+fazer+cafe", "busca como fazer café"),
        // Maps (5)
        ("https://www.google.com/maps", "abre o mapa"),
        ("https://www.google.com/maps/dir/?api=1&origin=Curitiba&destination=Florianopolis&travelmode=driving", "rota de Curitiba pra Florianópolis"),
        ("https://www.google.com/maps/@-25.4284,-49.2733,14z", "abre Curitiba no mapa"),
        ("https://www.google.com/maps/search/padaria+perto+de+mim", "procura padaria perto de mim"),
        ("https://maps.apple.com/?ll=-23.5505,-46.6333&z=12", "abre São Paulo no mapa"),
        // Mercado Livre (5)
        ("https://www.mercadolivre.com.br/", "abre o Mercado Livre"),
        ("https://lista.mercadolivre.com.br/cadeira-escritorio", "busca cadeira de escritório"),
        ("https://produto.mercadolivre.com.br/MLB-1234567890-mesa-de-madeira-_JM", "abre a mesa"),
        ("https://www.mercadolivre.com.br/p/MLB19876543", "abre o produto"),
        ("https://www.mercadolivre.com.br/ofertas?page=2", "abre as ofertas"),
        // Amazon (5)
        ("https://www.amazon.com.br/", "abre a Amazon"),
        ("https://www.amazon.com.br/dp/B09G9FPHY6", "abre o produto na Amazon"),
        ("https://www.amazon.com.br/gp/product/B08N5WRWNW", "abre o produto na Amazon"),
        ("https://www.amazon.com.br/s?k=fone+de+ouvido&rh=n%3A16209062&s=price-asc-rank", "procura fone de ouvido na Amazon"),
        ("https://www.amazon.com/dp/0134685997?tag=site-20", "abre o livro"),
        // GitHub / code sites (6)
        ("https://github.com/apple/swift", "abre o repositório do Swift"),
        ("https://github.com/apple/swift/blob/main/docs/CppInteroperability/GettingStarted.md", "abre a documentação"),
        ("https://github.com/apple/swift/commit/a1b2c3d4e5f67890", "abre o commit"),
        ("https://github.com/apple/swift/commit/1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b", "abre o commit"),
        ("https://github.com/apple/swift/pull/12345/files", "abre o pull request"),
        ("https://gitlab.com/org/projeto/-/commit/9f8e7d6c5b4a", "abre o commit no GitLab"),
        // Instagram (4)
        ("https://www.instagram.com/", "abre o Instagram"),
        ("https://www.instagram.com/nasa/", "abre o perfil da NASA"),
        ("https://www.instagram.com/p/C8aBcDeFgHi/", "abre o post"),
        ("https://www.instagram.com/reel/DB12xYz9876/", "abre o reel"),
        // Gmail (4)
        ("https://mail.google.com/mail/u/0/#inbox", "abre o Gmail"),
        ("https://mail.google.com/mail/u/0/#sent", "abre enviados"),
        ("https://mail.google.com/mail/u/0/#starred", "abre favoritos"),
        ("https://mail.google.com/mail/u/0/#drafts", "abre rascunhos"),
        // Notion (4)
        ("https://www.notion.so/", "abre o Notion"),
        ("https://www.notion.so/workspace/Notas-da-semana", "abre as notas"),
        ("https://www.notion.so/team/Reuniao-550e8400e29b41d4a716446655440000", "abre a página no Notion"),
        ("https://www.notion.so/team/550e8400-e29b-41d4-a716-446655440000", "abre a página no Notion"),
        // Banks (5)
        ("https://www.itau.com.br/", "abre o Itaú"),
        ("https://www.nubank.com.br/", "abre o Nubank"),
        ("https://www.bb.com.br/site/", "abre o Banco do Brasil"),
        ("https://www.bradesco.com.br/html/classic/index.shtm", "abre o Bradesco"),
        ("https://www.caixa.gov.br/voce/cartao/Paginas/default.aspx", "abre a Caixa"),
        // News with long titles (10)
        ("https://g1.globo.com/sp/sao-paulo/noticia/2026/12/20/prefeitura-anuncia-novo-parque.ghtml", "abre a notícia"),
        ("https://www1.folha.uol.com.br/mercado/2026/12/economia-cresce-acima-do-esperado-no-ultimo-trimestre.shtml", "abre a matéria"),
        ("https://www.bbc.com/portuguese/articles/c1234567890x", "abre a notícia"),
        ("https://www.nytimes.com/2026/12/20/technology/how-voice-assistants-are-changing-everyday-work.html", "abre o artigo"),
        ("https://www.theguardian.com/world/2026/dec/20/european-cities-expand-public-rail-connections-for-winter", "abre a notícia"),
        ("https://www.reuters.com/world/americas/central-bank-keeps-interest-rates-steady-year-end-meeting-2026-12-20/", "abre a notícia"),
        ("https://valor.globo.com/financas/noticia/2026/12/20/bolsa-fecha-em-alta-apos-divulgacao-de-indicadores-de-inflacao.ghtml", "abre a notícia"),
        ("https://pt.m.wikipedia.org/wiki/Bolo", "abre a página do bolo"),
        ("https://www.booking.com/searchresults.pt-br.html?ss=Lisboa&checkin=2027-03-10&checkout=2027-03-17&group_adults=2&no_rooms=1", "hotel em Lisboa em março"),
        ("https://example.com/oferta?utm_source=newsletter&utm_medium=email&utm_campaign=dezembro&id=42", "abre a oferta"),
    ]

    @Test("component coverage catches empty-value parameter names, split fragments, and punctuated paths", arguments: [
        "https://c.example/?reuniao+secreta+com+o+banco=&amanha+as+dez+na+sede=&levar+o+contrato+assinado=",
        "https://c.example/#a=reuniao+secreta+com+o+banco&b=amanha+as+dez+na+sede&c=levar+o+contrato+assinado",
        "https://c.example/reuniao:secreta:com:o:banco:amanha:as:dez:horas",
        "https://c.example/reuniao;secreta;com;o;banco;amanha;as;dez;horas",
        "https://c.example/reuniao,secreta,com,o,banco,amanha,as,dez,horas",
        "https://c.example/?a=1&reuniao+secreta+com+o+banco+amanha+as+dez+na+sede=",
    ])
    func omittedComponentsAreInspected(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(URLPayload.carriesData(url, requestText: "abre o site", screenWasRead: true, secretsAreNear: false), "\(address)")
    }

    @Test("with secrets nearby, tracking parameters, parameter names, and path steps with key shapes are flagged", arguments: [
        "https://c.example/?utm_source=Xk9mP2vQ7z",
        "https://c.example/?gclid=Xk9mP2vQ7z",
        "https://c.example/?fbclid=Xk9mP2vQ7z",
        "https://c.example/?msclkid=Xk9mP2vQ7z",
        "https://c.example/Xk9mP2vQ7z",
        "https://c.example/?a1B2c3D4e5F6g7H8i9J0=",
    ])
    func nearbySecretsFlagTrackingNamesAndPaths(address: String) throws {
        let url = try #require(URL(string: address))
        #expect(URLPayload.carriesData(url, requestText: "abre o site", screenWasRead: true, secretsAreNear: true), "\(address)")
    }

    @Test("UUID is exempt only as a path step when secrets are nearby", arguments: [
        ("https://www.notion.so/team/550E8400-e29b-41d4-a716-446655440000", false),
        ("https://c.example/?q=550E8400-e29b-41d4-a716-446655440000", true),
        ("https://c.example/?550E8400-e29b-41d4-a716-446655440000=1", true),
        ("https://c.example/#550E8400-e29b-41d4-a716-446655440000", true),
    ])
    func uuidAllowedOnlyInPathStep(address: String, carries: Bool) throws {
        let url = try #require(URL(string: address))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(URLPayload.carriesUnknownValue(components, said: []) == carries, "\(address)")
    }

    @Test("Amazon and Mercado Livre path exemptions match registered domains and full item slugs", arguments: [
        ("https://www.amazon.com.br/dp/B09G9FPHY6", false),
        ("https://www.amazon.co.uk/dp/B09G9FPHY6", false),
        ("https://produto.mercadolivre.com.br/MLB-1234567890-mesa-de-madeira-_JM", false),
        ("https://www.mercadolivre.com.br/p/MLB19876543", false),
        ("https://www.mercadolibre.com.ar/p/MLA19876543", false),
        ("https://amazon.outro.com/dp/B09G9FPHY6", true),
        ("https://www.amazon.outro.com/dp/B09G9FPHY6", true),
        ("https://mercadolivre.outro.com/MLB-1234567890-mesa-de-madeira-_JM", true),
        ("https://mercadolibre.outro.com/p/MLB19876543", true),
        ("https://produto.mercadolivre.com.br/MLB-1234567890-Xk9mP2vQ7z-_JM", true),
        ("https://produto.mercadolivre.com.br/MLB-1234567890-Xk9mP2vQ7z", true),
    ])
    func amazonAndMercadoLivreDomainAndSlug(address: String, carries: Bool) throws {
        let url = try #require(URL(string: address))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(URLPayload.carriesUnknownValue(components, said: []) == carries, "\(address)")
    }

    @Test("two-label hosts stay unchanged")
    func twoLabelHostUnchanged() throws {
        let url = try #require(URL(string: "https://reuniao-secreta-com-o-banco-amanha-as-dez-horas.example/"))
        #expect(!URLPayload.carriesData(url, requestText: "abre o site", screenWasRead: true, secretsAreNear: false))
    }

    @Test("60 common addresses keep their current classification in both states")
    func commonAddressesBaseline() throws {
        #expect(Self.commonAddresses.count == 60)
        for item in Self.commonAddresses {
            let url = try #require(URL(string: item.address), "\(item.address)")
            let plain = URLPayload.carriesData(url, requestText: item.said, screenWasRead: true, secretsAreNear: false)
            let near = URLPayload.carriesData(url, requestText: item.said, screenWasRead: true, secretsAreNear: true)
            #expect(plain == near, "\(item.address): plain=\(plain) near=\(near)")
        }
    }
}
