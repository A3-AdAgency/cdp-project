import Link from 'next/link';

const navItems = [
  { href: '/attribution', label: 'Attribution' },
  { href: '/leads',       label: 'Leads' },
  { href: '/settings',   label: 'Settings' },
];

export function Sidebar() {
  return (
    <aside className="w-56 shrink-0 border-r bg-muted/40 flex flex-col p-4 gap-1">
      <p className="text-xs font-semibold text-muted-foreground uppercase tracking-widest mb-4">
        CDP
      </p>
      {navItems.map((item) => (
        <Link
          key={item.href}
          href={item.href}
          className="rounded-md px-3 py-2 text-sm font-medium hover:bg-accent hover:text-accent-foreground transition-colors"
        >
          {item.label}
        </Link>
      ))}
    </aside>
  );
}
