import Foundation

func testDiscordSetup() throws {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let bot = try decoder.decode(DiscordSetup.Bot.self, from: Data("""
        {"id":"1234","name":"Приложение","bot":{"id":"1234","username":"TableScribe"}}
        """.utf8))
    precondition(bot.displayName == "TableScribe")
    let invite = URLComponents(url: bot.invitation, resolvingAgainstBaseURL: false)!
    precondition(invite.scheme == "https" && invite.host == "discord.com" && invite.path == "/oauth2/authorize")
    precondition(Dictionary(uniqueKeysWithValues: (invite.queryItems ?? []).map { ($0.name, $0.value ?? "") }) ==
        ["client_id": "1234", "scope": "bot", "integration_type": "0", "permissions": "1049600"])
    do {
        _ = try DiscordSetup(token: "invalid\nheader")
        preconditionFailure("Токен с переводом строки должен быть отклонён")
    } catch DiscordSetup.Failure.invalidToken {}

    let guild = try decoder.decode(DiscordSetup.Guild.self, from: Data("""
        {"owner_id":"99","roles":[{"id":"1","permissions":"1049600"},{"id":"2","permissions":"0"},{"id":"3","permissions":"0"}]}
        """.utf8))
    let channels = try decoder.decode([DiscordSetup.Channel].self, from: Data("""
        [
          {"id":"ch1","type":2,"name":"1","permission_overwrites":[]},
          {"id":"ch2","type":13,"name":"stage","permission_overwrites":[]},
          {"id":"ch3","type":2,"name":"hidden","permission_overwrites":[{"id":"1","type":0,"allow":"0","deny":"1024"}]},
          {"id":"ch4","type":2,"name":"2","permission_overwrites":[
            {"id":"1","type":0,"allow":"0","deny":"1024"},
            {"id":"2","type":0,"allow":"1024","deny":"0"}
          ]},
          {"id":"ch5","type":2,"name":"blocked","permission_overwrites":[{"id":"1234","type":1,"allow":"0","deny":"1048576"}]},
          {"id":"ch6","type":2,"name":"3","permission_overwrites":[
            {"id":"2","type":0,"allow":"0","deny":"1048576"},
            {"id":"3","type":0,"allow":"1048576","deny":"0"}
          ]}
        ]
        """.utf8))
    let allowed = DiscordSetup.allowedChannels(channels, guild: guild, guildID: "1", userID: "1234", roles: ["2", "3"])
    precondition(allowed.map(\.name) == ["1", "2", "3"])
    precondition(allowed.map(\.id) == ["ch1", "ch4", "ch6"])
    precondition(DiscordSetup.allowedChannels(channels, guild: guild, guildID: "1", userID: "1234", roles: []).map(\.name) == ["1", "3"])
    precondition(DiscordSetup.allowedChannels(channels, guild: guild, guildID: "1", userID: "99", roles: []).count == 5)
    let first = DiscordSetup.ServerAccess(id: "a", name: "D&D", channels: allowed)
    let other = (1...6).map { DiscordSetup.VoiceChannel(id: "other-\($0)", name: "\($0)") }
    let eight = DiscordChannelList([first, .init(id: "b", name: "Pathfinder", channels: Array(other.prefix(5))),
                                    .init(id: "c", name: "Недоступен", channels: nil)])
    let nine = DiscordChannelList([first, .init(id: "b", name: "Pathfinder", channels: other)])
    precondition(eight.count == 8 && !eight.showsSearch && eight.groups.count == 2)
    precondition(nine.count == 9 && nine.showsSearch)
    precondition(nine.matching(" pathFINDER ").first?.channels == other)
    precondition(nine.matching("2").flatMap(\.channels).map(\.id) == ["ch4", "other-2"])
    precondition(nine.matching("nothing").isEmpty && nine.showsSearch)
    precondition(nine.selection(preferredID: nil) == nil)
    precondition(nine.selection(preferredID: "other-2")?.server == "Pathfinder")
    precondition(eight.selection(preferredID: "other-6") == nil)
    precondition(DiscordChannelList([]).selection(preferredID: "ch4") == nil)
    let sole = DiscordChannelList([.init(id: "a", name: "D&D", channels: [allowed[2]])])
    precondition(sole.selection(preferredID: "ch4")?.channel.id == "ch6")
    precondition(sole.selection(preferredID: nil)?.channel.id == "ch6")
    print("OK: Discord — поиск с 9 каналов, выбор по ID, удалённый и единственный канал")
    print("OK: Discord — ссылка приглашения и права голосовых каналов с учётом ролей и исключений")
}
