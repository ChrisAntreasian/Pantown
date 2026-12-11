// District economics — pure resolution/discount/validation math (ticket 021).
// Mirrors the server: district columns override global bank_parameters
// fallbacks; volume discounts are integer floor math; the RPCs stay the
// authority — if a preview ever disagrees, the server wins.

// ---------------------------------------------------------------------------
// Shapes
// ---------------------------------------------------------------------------

/** One volume-discount tier: pixels-owned threshold + percent off. */
export interface VolumeDiscountTier {
	at_least: number; // pixels the owner must already hold in the district
	discount_pct: number; // percent off the pixel cost (0-100, integer)
}

/** District volume-discount rule; null/absent = off (the default). */
export interface VolumeDiscount {
	tiers: VolumeDiscountTier[];
}

/** Raw per-district econ row (nullable columns = inherit global fallback). */
export interface DistrictEconRow {
	pixel_cost: number | null;
	reclaim_cost: number | null;
	place_tax_pct: number | null;
	reclaim_tax_pct: number | null;
	rent_yield_pct: number | null;
	volume_discount: VolumeDiscount | null;
}

/** Global bank_parameters fallbacks (the 002 seeded knobs). */
export interface GlobalEconDefaults {
	pixel_ink_cost: number;
	place_tax_percent: number;
	reclaim_tax_percent: number;
	rent_yield_percent: number;
}

/** Fully resolved rates for one district (what previews/tooltips show). */
export interface ResolvedDistrictRates {
	pixel_cost: number;
	reclaim_cost: number; // flat fee per reclaim; 0 = none
	place_tax_pct: number;
	reclaim_tax_pct: number;
	rent_yield_pct: number;
	volume_discount: VolumeDiscount | null;
}

// ---------------------------------------------------------------------------
// Rate resolution (mirrors public.district_rates)
// ---------------------------------------------------------------------------

/** Resolve one district's rates: district value when set, else the global. */
export function resolveDistrictRates(
	district: DistrictEconRow | null,
	globals: GlobalEconDefaults
): ResolvedDistrictRates {
	return {
		pixel_cost: district?.pixel_cost ?? globals.pixel_ink_cost,
		reclaim_cost: district?.reclaim_cost ?? 0,
		place_tax_pct: district?.place_tax_pct ?? globals.place_tax_percent,
		reclaim_tax_pct: district?.reclaim_tax_pct ?? globals.reclaim_tax_percent,
		rent_yield_pct: district?.rent_yield_pct ?? globals.rent_yield_percent,
		volume_discount: district?.volume_discount ?? null
	};
}

// ---------------------------------------------------------------------------
// Volume discount (mirrors place_pixel's tier selection + integer math)
// ---------------------------------------------------------------------------

/**
 * Best eligible discount percent: the highest discount_pct among tiers whose
 * at_least the owner has already met within the district. Null when no tier
 * is eligible (rule off, or not enough pixels yet).
 */
export function volumeDiscountPercent(
	tiers: VolumeDiscount | null,
	placedInDistrict: number
): number | null {
	if (!tiers || !Array.isArray(tiers.tiers)) return null;
	let best: number | null = null;
	for (const t of tiers.tiers) {
		if (
			Number.isInteger(t.at_least) &&
			Number.isInteger(t.discount_pct) &&
			t.at_least >= 1 &&
			t.discount_pct >= 0 &&
			t.discount_pct <= 100 &&
			placedInDistrict >= t.at_least
		) {
			if (best === null || t.discount_pct > best) best = t.discount_pct;
		}
	}
	return best;
}

/**
 * Discounted pixel cost — integer floor reduction, mirroring place_pixel:
 * cost = base - floor(base * pct / 100), clamped to >= 1 when base >= 1
 * (a paid pixel is never free; pixels.ink_cost > 0). Base 0 stays 0.
 */
export function discountedPixelCost(
	baseCost: number,
	placedInDistrict: number,
	tiers: VolumeDiscount | null
): number {
	if (!Number.isInteger(baseCost) || baseCost < 0) {
		throw new Error('discountedPixelCost: base cost must be a non-negative integer');
	}
	const pct = volumeDiscountPercent(tiers, placedInDistrict);
	if (pct === null || pct === 0 || baseCost < 1) return baseCost;
	const reduced = baseCost - Math.floor((baseCost * pct) / 100);
	return baseCost >= 1 ? Math.max(1, reduced) : 0;
}

// ---------------------------------------------------------------------------
// Bank panel form validation (mirrors admin_set_district_econ)
// ---------------------------------------------------------------------------

/** A district econ form: integer fields as strings ('' = clear -> fallback). */
export interface DistrictEconForm {
	pixel_cost: string;
	reclaim_cost: string;
	place_tax_pct: string;
	reclaim_tax_pct: string;
	rent_yield_pct: string;
	volume_discount_on: boolean;
	tiers: { at_least: string; discount_pct: string }[];
}

const INT_RE = /^\d+$/;

/** Validate the bank panel's district econ form; returns error strings. */
export function validateDistrictEconForm(form: DistrictEconForm): string[] {
	const errors: string[] = [];
	const intFields: { key: keyof Omit<DistrictEconForm, 'volume_discount_on' | 'tiers'>; label: string; max?: number }[] = [
		{ key: 'pixel_cost', label: 'pixel cost' },
		{ key: 'reclaim_cost', label: 'reclaim cost' },
		{ key: 'place_tax_pct', label: 'place tax %', max: 100 },
		{ key: 'reclaim_tax_pct', label: 'reclaim tax %', max: 100 },
		{ key: 'rent_yield_pct', label: 'rent yield %' }
	];
	for (const f of intFields) {
		const raw = form[f.key].trim();
		if (raw === '') continue; // clearing = inherit global fallback
		if (!INT_RE.test(raw)) {
			errors.push(`${f.label}: whole numbers only`);
			continue;
		}
		const n = Number(raw);
		if (!Number.isSafeInteger(n)) errors.push(`${f.label}: value too large`);
		else if (f.max !== undefined && n > f.max) errors.push(`${f.label}: must be 0-${f.max}`);
	}

	if (form.volume_discount_on) {
		if (form.tiers.length === 0) errors.push('volume discount: add at least one tier');
		if (form.tiers.length > 10) errors.push('volume discount: at most 10 tiers');
		form.tiers.forEach((t, i) => {
			const a = t.at_least.trim();
			const p = t.discount_pct.trim();
			if (!INT_RE.test(a) || Number(a) < 1) {
				errors.push(`tier ${i + 1}: at_least must be a whole number >= 1`);
			}
			if (!INT_RE.test(p) || Number(p) > 100) {
				errors.push(`tier ${i + 1}: discount % must be 0-100`);
			}
		});
	}
	return errors;
}

/** Serialize a validated form for admin_set_district_econ; '' -> null. */
export function districtEconFormToRpc(
	form: DistrictEconForm
): {
	pixel_cost: number | null;
	reclaim_cost: number | null;
	place_tax_pct: number | null;
	reclaim_tax_pct: number | null;
	rent_yield_pct: number | null;
	volume_discount: VolumeDiscount | null;
} {
	const intOr = (raw: string): number | null => {
		const t = raw.trim();
		return t === '' ? null : Number(t);
	};
	return {
		pixel_cost: intOr(form.pixel_cost),
		reclaim_cost: intOr(form.reclaim_cost),
		place_tax_pct: intOr(form.place_tax_pct),
		reclaim_tax_pct: intOr(form.reclaim_tax_pct),
		rent_yield_pct: intOr(form.rent_yield_pct),
		volume_discount: form.volume_discount_on
			? {
					tiers: form.tiers.map((t) => ({
						at_least: Number(t.at_least.trim()),
						discount_pct: Number(t.discount_pct.trim())
					}))
				}
			: null
	};
}

// ---------------------------------------------------------------------------
// Colour picker (bank panel ink issuance — arbitrary colours, not palette)
// ---------------------------------------------------------------------------

const HEX_RE = /^[0-9A-Fa-f]{6}$/;

/**
 * Normalize free-text colour input to 6-hex (accepts optional leading '#'),
 * or null when invalid. Issued colours need not be palette entries.
 */
export function parseIssueColor(raw: string): string | null {
	const t = raw.trim().replace(/^#/, '');
	return HEX_RE.test(t) ? t.toLowerCase() : null;
}