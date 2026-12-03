using System.Diagnostics;

namespace TsdServer.Infrastructure;

public static class PortalApkSigner
{
    public static void Sign(PortalOptions options, string apkPath)
    {
        if (string.IsNullOrWhiteSpace(options.SigningKeystore) || !File.Exists(options.SigningKeystore))
            throw new InvalidOperationException("на портале не задан ключ подписи пакетов");
        if (string.IsNullOrWhiteSpace(options.SigningKeyAlias)
            || string.IsNullOrWhiteSpace(options.SigningStorePassword)
            || string.IsNullOrWhiteSpace(options.SigningKeyPassword))
            throw new InvalidOperationException("на портале не задан пароль ключа подписи");
        if (!File.Exists(options.ApkSignerJar))
            throw new InvalidOperationException("на портале нет apksigner");
        if (!File.Exists(options.ZipAlign))
            throw new InvalidOperationException("на портале нет zipalign");
        var directory = Path.GetDirectoryName(apkPath) ?? Path.GetTempPath();
        var aligned = Path.Combine(directory, Path.GetFileNameWithoutExtension(apkPath) + ".aligned.apk");
        var signed = Path.Combine(directory, Path.GetFileNameWithoutExtension(apkPath) + ".signed.apk");
        try
        {
            Run(options.ZipAlign, options.ZipAlign, "-p", "-f", "4", apkPath, aligned);
            var env = new Dictionary<string, string>
            {
                ["PORTAL_KS_PASS"] = options.SigningStorePassword,
                ["PORTAL_KEY_PASS"] = options.SigningKeyPassword
            };
            Run(
                options.JavaBin,
                options.JavaBin,
                "-jar", options.ApkSignerJar,
                "sign",
                "--ks", options.SigningKeystore,
                "--ks-key-alias", options.SigningKeyAlias,
                "--ks-pass", "env:PORTAL_KS_PASS",
                "--key-pass", "env:PORTAL_KEY_PASS",
                "--out", signed,
                aligned,
                env);
            Run(options.JavaBin, options.JavaBin, "-jar", options.ApkSignerJar, "verify", signed);
            File.Copy(signed, apkPath, true);
        }
        finally
        {
            TryDelete(aligned);
            TryDelete(signed);
            TryDelete(signed + ".idsig");
        }
    }

    static void Run(string name, string file, params object[] args)
    {
        Dictionary<string, string>? env = null;
        var values = new List<string>();
        foreach (var arg in args)
        {
            if (arg is Dictionary<string, string> map)
                env = map;
            else
                values.Add(arg.ToString() ?? "");
        }
        var process = new Process();
        process.StartInfo.FileName = file;
        process.StartInfo.UseShellExecute = false;
        process.StartInfo.RedirectStandardOutput = true;
        process.StartInfo.RedirectStandardError = true;
        if (env is not null)
        {
            foreach (var pair in env)
                process.StartInfo.Environment[pair.Key] = pair.Value;
        }
        foreach (var value in values)
            process.StartInfo.ArgumentList.Add(value);
        process.Start();
        var stdoutTask = process.StandardOutput.ReadToEndAsync();
        var stderrTask = process.StandardError.ReadToEndAsync();
        if (!process.WaitForExit(180_000))
        {
            try
            {
                process.Kill(true);
            }
            catch
            {
            }
            throw new InvalidOperationException(name + " не завершился");
        }
        var stdout = stdoutTask.GetAwaiter().GetResult();
        var stderr = stderrTask.GetAwaiter().GetResult();
        if (process.ExitCode == 0)
            return;
        var detail = (stderr + " " + stdout).Trim();
        if (detail.Length > 300)
            detail = detail[..300];
        throw new InvalidOperationException(string.IsNullOrWhiteSpace(detail) ? name + " завершился с ошибкой" : detail);
    }

    static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path))
                File.Delete(path);
        }
        catch
        {
        }
    }
}
