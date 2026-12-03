using System.Text;
using PastePlus.Updates;
using Velopack.Logging;
using Velopack.Sources;

namespace PastePlus.Tests;

public class SignedFeedSourceTests
{
    private const string Feed = """{"Assets":[{"PackageId":"PastePlus","Version":"0.1.1","Type":"Full","FileName":"PastePlus-0.1.1-full.nupkg","SHA256":"abc","Size":1}]}""";

    [Fact]
    public async Task AcceptsCorrectlySignedFeed()
    {
        var (privateKey, publicKey) = FeedSignature.CreateKeyPair();
        var downloader = new FakeDownloader(Feed, FeedSignature.Sign(privateKey, Encoding.UTF8.GetBytes(Feed)));
        var source = new SignedFeedSource("https://example.com/updates", publicKey, downloader);

        var feed = await source.GetReleaseFeed(NullVelopackLogger.Instance, "PastePlus", "win");

        Assert.Equal("https://example.com/updates/releases.win.json", downloader.RequestedFeed);
        Assert.Equal("0.1.1", Assert.Single(feed.Assets).Version.ToString());
    }

    [Fact]
    public async Task RejectsTamperedFeed()
    {
        var (privateKey, publicKey) = FeedSignature.CreateKeyPair();
        var signature = FeedSignature.Sign(privateKey, Encoding.UTF8.GetBytes(Feed));
        var downloader = new FakeDownloader(Feed.Replace("abc", "evil"), signature);
        var source = new SignedFeedSource("https://example.com/updates", publicKey, downloader);

        await Assert.ThrowsAsync<FeedSignatureException>(() => source.GetReleaseFeed(NullVelopackLogger.Instance, "PastePlus", "win"));
    }

    [Fact]
    public void RejectsSignatureFromAnotherKey()
    {
        var (otherPrivate, _) = FeedSignature.CreateKeyPair();
        var (_, publicKey) = FeedSignature.CreateKeyPair();
        var bytes = Encoding.UTF8.GetBytes(Feed);

        Assert.False(FeedSignature.Verify(publicKey, bytes, FeedSignature.Sign(otherPrivate, bytes)));
        Assert.False(FeedSignature.Verify(publicKey, bytes, "not base64!"));
        Assert.False(FeedSignature.Verify(publicKey, bytes, Convert.ToBase64String(new byte[10])));
    }

    [Fact]
    public void MatchesRfc8032TestVector()
    {
        // RFC 8032 §7.1 TEST 1：密钥是 32 字节原始私钥种子 / 公钥，换签名库后已生成的密钥仍然可用。
        var privateKey = Convert.ToBase64String(Convert.FromHexString("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"));
        var publicKey = Convert.ToBase64String(Convert.FromHexString("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"));
        var signature = Convert.ToBase64String(Convert.FromHexString(
            "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"));

        Assert.Equal(signature, FeedSignature.Sign(privateKey, []));
        Assert.True(FeedSignature.Verify(publicKey, [], signature));
    }

    private sealed class FakeDownloader(string feed, string signature) : IFileDownloader
    {
        public string? RequestedFeed { get; private set; }

        public Task<byte[]> DownloadBytes(string url, IDictionary<string, string>? headers = null, double timeout = 30)
        {
            RequestedFeed = url;
            return Task.FromResult(Encoding.UTF8.GetBytes(feed));
        }

        public Task<string> DownloadString(string url, IDictionary<string, string>? headers = null, double timeout = 30) =>
            Task.FromResult(url.EndsWith(".sig") ? signature : feed);

        public Task DownloadFile(string url, string targetFile, Action<int> progress, IDictionary<string, string>? headers = null, double timeout = 30, CancellationToken cancelToken = default) =>
            throw new NotSupportedException();
    }
}
