using System.Text;
using System.Text.Json;
using Amazon.Lambda.Core;
using Amazon.SecretsManager;
using Amazon.SecretsManager.Model;

[assembly: LambdaSerializer(typeof(Amazon.Lambda.Serialization.SystemTextJson.DefaultLambdaJsonSerializer))]

namespace DiscordNotifier;

public class Function
{
    private static readonly HttpClient Http = new();
    private static readonly AmazonSecretsManagerClient Secrets = new();

    public async Task<string> FunctionHandler(JsonElement input, ILambdaContext context)
    {
        var secretId = Environment.GetEnvironmentVariable("DISCORD_SECRET_ID")
            ?? throw new InvalidOperationException("DISCORD_SECRET_ID is not set.");

        var secret = await Secrets.GetSecretValueAsync(new GetSecretValueRequest { SecretId = secretId });
        var webhookUrl = secret.SecretString?.Trim()
            ?? throw new InvalidOperationException("Secret has no SecretString.");
        context.Logger.LogInformation("Secret read from Secrets Manager.");

        var message = ExtractMessage(input);
        if (message.Length > 2000) message = message[..2000];

        var payload = JsonSerializer.Serialize(new { content = message });
        using var response = await Http.PostAsync(
            webhookUrl, new StringContent(payload, Encoding.UTF8, "application/json"));

        context.Logger.LogInformation($"Discord responded with HTTP {(int)response.StatusCode}.");
        response.EnsureSuccessStatusCode();
        return $"Posted to Discord (HTTP {(int)response.StatusCode})";
    }

    // Supports {"message":"..."} (manual test) and SNS events (used later in Task 14).
    private static string ExtractMessage(JsonElement input)
    {
        if (input.ValueKind == JsonValueKind.Object)
        {
            if (input.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String)
                return m.GetString() ?? "";
            if (input.TryGetProperty("Records", out var recs) && recs.ValueKind == JsonValueKind.Array
                && recs.GetArrayLength() > 0
                && recs[0].TryGetProperty("Sns", out var sns)
                && sns.TryGetProperty("Message", out var sm) && sm.ValueKind == JsonValueKind.String)
                return sm.GetString() ?? "";
        }
        return "Test message from RepoSnitch Lambda (Task 13)";
    }
}
