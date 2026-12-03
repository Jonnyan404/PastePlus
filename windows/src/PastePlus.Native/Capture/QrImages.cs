using ZXing;
using ZXing.Common;
using ZXing.QrCode;

namespace PastePlus.Native.Capture;

/// <summary>二维码生成与读取共用一个轻量托管库，不引入图片框架。</summary>
public static class QrImages
{
    public static async Task<byte[]> GenerateAsync(string text)
    {
        if (string.IsNullOrWhiteSpace(text) || System.Text.Encoding.UTF8.GetByteCount(text) > 2000) throw new ArgumentException(L("请输入 1–2000 字节的二维码内容", "Enter 1–2000 bytes of QR code content."));
        var matrix = new QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 512, 512,
            new Dictionary<EncodeHintType, object> { [EncodeHintType.CHARACTER_SET] = "UTF-8", [EncodeHintType.MARGIN] = 4 });
        var pixels = new byte[512 * 512 * 4];
        for (var row = 0; row < 512; row++) for (var column = 0; column < 512; column++)
        {
            var offset = (row * 512 + column) * 4; var channel = matrix[column, row] ? (byte)0 : (byte)255;
            pixels[offset] = pixels[offset + 1] = pixels[offset + 2] = channel; pixels[offset + 3] = 255;
        }
        return await PixelImages.EncodeAsync(pixels, 512, 512);
    }

    public static async Task<string> ReadAsync(byte[] image)
    {
        var decoded = await PixelImages.DecodeAsync(image);
        var reader = new BarcodeReaderGeneric { AutoRotate = true, Options = new DecodingOptions { TryHarder = true, PossibleFormats = [BarcodeFormat.QR_CODE] } };
        var result = reader.Decode(new RGBLuminanceSource(decoded.Pixels, decoded.Width, decoded.Height, RGBLuminanceSource.BitmapFormat.BGRA32));
        return result?.Text ?? throw new InvalidOperationException(L("图片中没有识别到二维码", "No QR code found in image."));
    }
}
