import Testing

@testable import Browser

/// The cases of T3's packages/shared/src/preview.test.ts.
struct AddressTests {
  @Test(arguments: [
    ("localhost:3000/?next=https://example.com", "http://localhost:3000/?next=https://example.com"),
    ("//127.0.0.1:44605/health", "http://127.0.0.1:44605/health"),
    ("//example.com/docs", "https://example.com/docs"),
    ("localhost:5173", "http://localhost:5173/"),
    ("127.0.0.1:3000/path", "http://127.0.0.1:3000/path"),
    ("my-box.tailnet.ts.net", "https://my-box.tailnet.ts.net/"),
    ("cnn.com", "https://cnn.com/"),
    ("devbox:8080", "https://devbox:8080/"),
    (" https://example.com/a b ", "https://example.com/a%20b"),
    ("localhost:3000?q=a b", "http://localhost:3000/?q=a%20b"),
    ("127.0.0.1:3000#a b", "http://127.0.0.1:3000/#a%20b"),
    ("example.com:8080", "https://example.com:8080/"),
    ("[::1]:3000", "http://[::1]:3000/"),
    ("app.localhost:5173", "http://app.localhost:5173/"),
    ("app.localhost:5173/hello world", "http://app.localhost:5173/hello%20world"),
    ("api.dev.localhost:3000#my section", "http://api.dev.localhost:3000/#my%20section"),
    ("app.localhost/hello world", "http://app.localhost/hello%20world"),
    ("localhost?q=a b", "http://localhost/?q=a%20b"),
    ("localhost./health", "http://localhost./health"),
    ("localhost.?debug=1", "http://localhost./?debug=1"),
    ("192.168.1.5:3000", "https://192.168.1.5:3000/"),
    ("intranet\\report.pdf", "https://intranet/report.pdf"),
  ])
  func opensAddresses(input: String, expected: String) throws {
    #expect(try Address.resolve(input) == expected)
  }

  @Test(arguments: [
    ("https://alice@example.com", "https://alice@example.com/"),
    ("//alice@example.com", "https://alice@example.com/"),
    ("alice@example.com:8080", "https://alice@example.com:8080/"),
    ("alice@example.com/docs", "https://alice@example.com/docs"),
    ("alice@example.com\\docs", "https://alice@example.com/docs"),
    ("alice@intranet\\report.pdf", "https://alice@intranet/report.pdf"),
    ("alice@localhost", "http://alice@localhost/"),
    ("alice@app.localhost", "http://alice@app.localhost/"),
    ("alice@dev_box.localhost", "http://alice@dev_box.localhost/"),
    ("alice@café.localhost", "http://alice@xn--caf-dma.localhost/"),
    ("alice@127.1", "http://alice@127.0.0.1/"),
    ("alice@192.168.1.5", "https://alice@192.168.1.5/"),
  ])
  func opensAddressesWithNames(input: String, expected: String) throws {
    #expect(try Address.resolve(input) == expected)
  }

  @Test(arguments: [
    ("alice@example.com", "alice%40example.com"),
    ("first.last+tag@mail.example.co.uk", "first.last%2Btag%40mail.example.co.uk"),
    ("alice@127.1.example.com", "alice%40127.1.example.com"),
    ("localhost:3000 is not responding", "localhost%3A3000%20is%20not%20responding"),
    ("-a.localhost:3000/hello world", "-a.localhost%3A3000%2Fhello%20world"),
    ("10.0.0.0/8 vs 172.16.0.0/12", "10.0.0.0%2F8%20vs%20172.16.0.0%2F12"),
    ("16:9/4:3 ratio", "16%3A9%2F4%3A3%20ratio"),
    ("weather", "weather"),
    ("//eslint-disable-next-line", "%2F%2Feslint-disable-next-line"),
    ("how to center a div", "how%20to%20center%20a%20div"),
    ("what is cnn.com", "what%20is%20cnn.com"),
    ("what is https://example.com", "what%20is%20https%3A%2F%2Fexample.com"),
    ("what is 10:30", "what%20is%2010%3A30"),
    ("std::vector", "std%3A%3Avector"),
    ("note: buy milk", "note%3A%20buy%20milk"),
  ])
  func searchesForText(input: String, query: String) throws {
    #expect(try Address.resolve(input) == "https://duckduckgo.com/?q=\(query)")
  }

  @Test func searchesWithTheChosenEngine() throws {
    let google = SearchEngine.google.template(custom: "")
    #expect(try Address.resolve("how to center a div", search: google) == "https://www.google.com/search?q=how%20to%20center%20a%20div")
    #expect(try Address.resolve("cnn.com", search: google) == "https://cnn.com/")
    #expect(try Address.resolve("a&b", search: "https://search.example/?q=%s&lang=en") == "https://search.example/?q=a%26b&lang=en")
    #expect(SearchEngine.custom.template(custom: " https://search.example/?q=%s ") == "https://search.example/?q=%s")
    for unusable in ["https://search.example/?q=", "javascript:alert('%s')", "https://%s.example.com/", "https://%s@search.example/?q=%s"] {
      #expect(SearchEngine.custom.template(custom: unusable) == "https://duckduckgo.com/?q=%s")
    }
  }

  @Test(arguments: [
    ("127.0.0.2:3000/path", "http://127.0.0.2:3000/path"),
    ("127.0.0.2.example.com:3000", "https://127.0.0.2.example.com:3000/"),
    ("app.localhost:5173", "http://app.localhost:5173/"),
    ("0.0.0.0?debug=1", "http://0.0.0.0/?debug=1"),
    ("localhost:3000", "http://localhost:3000/"),
  ])
  func infersTheScheme(input: String, expected: String) throws {
    #expect(try Address.normalize(input) == expected)
  }

  @Test(arguments: [("about:blank", "about:"), ("mailto:alice@example.com", "mailto:"), ("javascript:alert(1)", "javascript:")])
  func refusesOtherSchemes(input: String, scheme: String) {
    #expect(throws: Address.Failure.unsupported(scheme)) { try Address.normalize(input) }
    #expect(throws: Address.Failure.unsupported(scheme)) { try Address.resolve(input) }
  }

  @Test func refusesWhatIsNoAddress() {
    #expect(throws: Address.Failure.parse) { try Address.normalize("https://user:password@example.com:bad/path?access_token=secret") }
    #expect(throws: Address.Failure.empty) { try Address.resolve("   ") }
  }

  /// As browsers read them.
  @Test(arguments: [
    ("HTTP://Example.COM:80/a/./b/../c", "http://example.com/a/c"),
    ("https:/example.com", "https://example.com/"),
    ("http://[0:0:0:0:0:0:0:1]:80/", "http://[::1]/"),
    ("http://localhost:443", "http://localhost:443/"),
    ("http://0x7f.0.0.1/", "http://127.0.0.1/"),
    ("http://example.com/%41 ?a='#\"", "http://example.com/%41%20?a=%27#%22"),
  ])
  func readsURLs(input: String, expected: String) {
    #expect(WebURL(input)?.href == expected)
  }

  @Test(arguments: ["http://", "http://a b/", "http://exa<mple.com", "http://[::1/", "http://example.com:99999", "ftp://example.com", "nothing"])
  func refusesBrokenURLs(input: String) {
    #expect(WebURL(input) == nil)
  }

  @Test func knowsThisMachineAndItsNetwork() {
    for host in ["localhost", "127.0.0.1", "127.8.9.1", "[::1]", "0.0.0.0", "app.localhost", "localhost."] { #expect(Hosts.isThisMachine(host)) }
    for host in ["example.com", "192.168.1.5", "127.0.0.2.example.com", "localhost.example.com"] { #expect(!Hosts.isThisMachine(host)) }
    for host in ["192.168.1.5", "10.1.2.3", "172.20.0.1", "100.100.1.1", "box.tailnet.ts.net", "devbox", "printer.local", "fd00::1"] {
      #expect(Hosts.isPrivate(host))
    }
    for host in ["example.com", "8.8.8.8", "172.32.0.1", "2001:db8::1"] { #expect(!Hosts.isPrivate(host)) }
  }
}
