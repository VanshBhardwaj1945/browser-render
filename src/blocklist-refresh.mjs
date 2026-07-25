// blocklist-refresh: scheduled (EventBridge cron) fetch of a malware-domain
// feed -> consolidated JSON list in S3. The render lambda loads that list on
// cold start. This is the "pull on a schedule, cache locally" pattern — the
// render hot path never calls this feed live.
import { S3Client, PutObjectCommand } from "@aws-sdk/client-s3"; // provided by the lambda runtime

const BUCKET = process.env.BLOCKLIST_BUCKET;
const KEY = process.env.BLOCKLIST_KEY;
const FEED = "https://urlhaus.abuse.ch/downloads/hostfile/"; // abuse.ch known-malware hosts
const s3 = new S3Client({});

export const handler = async () => {
  const res = await fetch(FEED, { headers: { "user-agent": "render-service-blocklist/1.0" } });
  if (!res.ok) throw new Error(`feed fetch failed: ${res.status}`);
  const text = await res.text();

  // hosts format: "127.0.0.1\tbaddomain.com"; skip comments/blank lines
  const domains = new Set();
  for (const line of text.split("\n")) {
    const l = line.trim();
    if (!l || l.startsWith("#")) continue;
    const parts = l.split(/\s+/);
    const domain = (parts.length > 1 ? parts[1] : parts[0]).toLowerCase();
    if (domain && domain !== "localhost") domains.add(domain);
  }

  const arr = [...domains];
  await s3.send(
    new PutObjectCommand({
      Bucket: BUCKET,
      Key: KEY,
      Body: JSON.stringify(arr),
      ContentType: "application/json",
    })
  );
  console.log(`blocklist refreshed: ${arr.length} domains -> s3://${BUCKET}/${KEY}`);
  return { count: arr.length };
};
