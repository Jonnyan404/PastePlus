using PastePlus.Updates;
using PastePlus.App;

// 用法：
//   dotnet run --project tools/PastePlus.FeedSigner -- keygen <私钥文件>
//   dotnet run --project tools/PastePlus.FeedSigner -- sign <私钥文件> <releases.win.json>
// 私钥文件只放在构建机上，绝不提交到仓库。

switch (args)
{
    case ["keygen", var keyFile]:
        if (File.Exists(keyFile))
        {
            Console.Error.WriteLine($"{keyFile} 已存在，为避免覆盖现有私钥，已取消。");
            return 1;
        }
        var (privateKey, publicKey) = FeedSignature.CreateKeyPair();
        File.WriteAllText(keyFile, privateKey);
        Console.WriteLine($"私钥已写入 {keyFile}，请妥善备份，不要提交到仓库。");
        Console.WriteLine("把下面的公钥填进 src/PastePlus.App/UpdateConfig.cs 的 PublicKey：");
        Console.WriteLine(publicKey);
        return 0;

    case ["sign", var keyFile, var feedFile]:
        var signature = FeedSignature.Sign(File.ReadAllText(keyFile), File.ReadAllBytes(feedFile));
        File.WriteAllText(feedFile + ".sig", signature);
        Console.WriteLine($"已生成 {feedFile}.sig");
        return 0;

    case ["verify", var feedFile]:
        if (!FeedSignature.Verify(UpdateConfig.PublicKey, File.ReadAllBytes(feedFile), File.ReadAllText(feedFile + ".sig")))
        {
            Console.Error.WriteLine("索引验签失败：请检查签名私钥是否对应客户端公钥。");
            return 1;
        }
        Console.WriteLine("索引验签通过，与客户端公钥一致。");
        return 0;

    default:
        Console.Error.WriteLine("用法：keygen <私钥文件> | sign <私钥文件> <releases.win.json> | verify <releases.win.json>");
        return 2;
}
