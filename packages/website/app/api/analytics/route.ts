import { collect } from "../../../server/analytics";

export async function POST(request: Request) {
  return new Response(null, { status: await collect(request) });
}
