using Org.BouncyCastle.Crypto.Parameters;
using Org.BouncyCastle.Crypto.Signers;
using Org.BouncyCastle.Security;

namespace PastePlus.Updates;

/// <summary>
/// 更新索引（releases.win.json）的 Ed25519 签名。签名文件 releases.win.json.sig 的内容是
/// 对索引原始字节签名后的 Base64 文本。Velopack 只用索引里的 SHA256 校验安装包，
/// 先验证索引签名，才能防止有人篡改服务器上的索引和安装包。
/// 用纯托管的 BouncyCastle 实现：不带原生 DLL，没装 VC++ 运行库的电脑上也能校验。
/// 密钥是 32 字节原始公钥 / 私钥种子的 Base64。
/// </summary>
public static class FeedSignature
{
    public static bool Verify(string publicKeyBase64, byte[] feed, string signatureBase64)
    {
        try
        {
            var publicKey = new Ed25519PublicKeyParameters(Convert.FromBase64String(publicKeyBase64.Trim()));
            var signature = Convert.FromBase64String(signatureBase64.Trim());
            if (signature.Length != Ed25519PrivateKeyParameters.SignatureSize) return false;
            var verifier = new Ed25519Signer();
            verifier.Init(false, publicKey);
            verifier.BlockUpdate(feed, 0, feed.Length);
            return verifier.VerifySignature(signature);
        }
        catch (Exception error) when (error is FormatException or ArgumentException)
        {
            return false;
        }
    }

    /// <summary>生成密钥对（Base64）。只在构建机上通过 FeedSigner 工具调用。</summary>
    public static (string PrivateKey, string PublicKey) CreateKeyPair()
    {
        var key = new Ed25519PrivateKeyParameters(new SecureRandom());
        return (Convert.ToBase64String(key.GetEncoded()), Convert.ToBase64String(key.GeneratePublicKey().GetEncoded()));
    }

    public static string Sign(string privateKeyBase64, byte[] feed)
    {
        var signer = new Ed25519Signer();
        signer.Init(true, new Ed25519PrivateKeyParameters(Convert.FromBase64String(privateKeyBase64.Trim())));
        signer.BlockUpdate(feed, 0, feed.Length);
        return Convert.ToBase64String(signer.GenerateSignature());
    }
}
