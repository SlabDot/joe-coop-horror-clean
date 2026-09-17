--!strict
-- Staff roles (GDD §14): hire cost, slot limit and per-level upgrade cost and work rate. Placeholder numbers.

export type StaffRole = "Cleaner" | "Chef" | "Waiter" | "Farmer" | "Rancher" | "Manager"

-- levels[1] is the hired level (cost 0); levels[n].cost upgrades from n - 1 to n.
-- workRate is jobs per minute for one staff member.
export type StaffLevel = {
	cost: number,
	workRate: number,
}

export type StaffDef = {
	role: StaffRole,
	name: string,
	hireCost: number,
	maxCount: number,
	levels: { StaffLevel },
}

local Staff: { [StaffRole]: StaffDef } = {
	Cleaner = {
		role = "Cleaner",
		name = "Cleaner",
		hireCost = 100,
		maxCount = 3,
		levels = {
			{ cost = 0, workRate = 4 },
			{ cost = 500, workRate = 6 },
			{ cost = 2000, workRate = 9 },
		},
	},
	Chef = {
		role = "Chef",
		name = "Chef",
		hireCost = 250,
		maxCount = 3,
		levels = {
			{ cost = 0, workRate = 3 },
			{ cost = 1000, workRate = 4.5 },
			{ cost = 4000, workRate = 6 },
		},
	},
	Farmer = {
		role = "Farmer",
		name = "Farmer",
		hireCost = 300,
		maxCount = 2,
		levels = {
			{ cost = 0, workRate = 5 },
			{ cost = 1500, workRate = 7 },
			{ cost = 6000, workRate = 10 },
		},
	},
	Waiter = {
		role = "Waiter",
		name = "Waiter",
		hireCost = 200,
		maxCount = 3,
		levels = {
			{ cost = 0, workRate = 4 },
			{ cost = 800, workRate = 6 },
			{ cost = 3000, workRate = 8 },
		},
	},
	Rancher = {
		role = "Rancher",
		name = "Rancher",
		hireCost = 1000,
		maxCount = 2,
		levels = {
			{ cost = 0, workRate = 3 },
			{ cost = 3000, workRate = 5 },
			{ cost = 9000, workRate = 7 },
		},
	},
}

return Staff
