using System.Security.Cryptography;
using System.Text;
using PastePlus.Core.Models;

namespace PastePlus.Core.Records;

public static class ContentHasher
{
    /// <summary>SHA256(kind + 0x00 + 内容)，小写十六进制。算法与 mac 版 ContentHasher 相同。</summary>
    public static string Hash(ClipboardKind kind, ReadOnlySpan<byte> content)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        hash.AppendData(Encoding.UTF8.GetBytes(kind.ToStorage()));
        hash.AppendData([0]);
        hash.AppendData(content);
        return Convert.ToHexStringLower(hash.GetHashAndReset());
    }
}
