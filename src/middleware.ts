import { NextRequest, NextResponse } from 'next/server';

export async function middleware(request: NextRequest) {
  const response = NextResponse.next();

  // Inject visitor_id cookie if missing (server-authoritative, 1-year expiry)
  if (!request.cookies.get('__cdp_vid')) {
    const visitorId = crypto.randomUUID();
    response.cookies.set('__cdp_vid', visitorId, {
      httpOnly: true,
      secure: true,
      sameSite: 'lax',
      maxAge: 60 * 60 * 24 * 365, // 1 year
      path: '/',
    });
  }

  return response;
}

export const config = {
  matcher: ['/((?!api|_next/static|_next/image|favicon.ico).*)'],
};
