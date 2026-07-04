import { notFound } from 'next/navigation';
import { createClient } from '@/lib/supabase/server';
import { TrackingScript } from '@/components/tracking/TrackingScript';

interface PageProps {
  params: { slug: string };
}

export default async function ClinicLandingPage({ params }: PageProps) {
  const supabase = createClient();

  const { data: org } = await supabase
    .from('organizations')
    .select('id, name, slug')
    .eq('slug', params.slug)
    .single();

  if (!org) notFound();

  return (
    <>
      <TrackingScript />
      <main className="min-h-screen flex flex-col items-center justify-center p-8">
        <h1 className="text-4xl font-bold">{org.name}</h1>
        <p className="mt-4 text-muted-foreground">
          Agende sua consulta agora mesmo.
        </p>
        {/* Phase 3+: form with hidden tracking fields will go here */}
      </main>
    </>
  );
}
