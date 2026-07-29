#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WeaponKind {
    Weapon,
    VehicleOrTurret,
}

pub fn lookup(raw_id: &str) -> Option<(&'static str, WeaponKind)> {
    let id = normalize(raw_id);
    let result = match id {
        "BP_AGTurretTwoWeaponActor_C" => ("Anti-Air Turret", WeaponKind::VehicleOrTurret),
        "BP_AssaultRifle_WeaponActor_C" => ("Assault Rifle", WeaponKind::Weapon),
        "BP_BansheeBombLauncherWeaponActor_C" => {
            ("Banshee Fuel Rod Cannon", WeaponKind::VehicleOrTurret)
        }
        "BP_BansheeDualCannonWeaponActor_C" => {
            ("Banshee Plasma Cannons", WeaponKind::VehicleOrTurret)
        }
        "BP_BattleRifle_WeaponActor_C" => ("Battle Rifle", WeaponKind::Weapon),
        "BP_BeamRifle_WeaponActor_C" => ("Beam Rifle", WeaponKind::Weapon),
        "BP_ConcussionRifle_WeaponActor_C" => ("Concussion Rifle", WeaponKind::Weapon),
        "BP_Destroyer_BurdenOfProof_WeaponActor_C" => ("Burden of Proof", WeaponKind::Weapon),
        "BP_DMR_WeaponActor_C" => ("DMR", WeaponKind::Weapon),
        "BP_EnergySword_WeaponActor_C" => ("Energy Sword", WeaponKind::Weapon),
        "BP_FlakCannon_WeaponActor_C" => ("Fuel Rod Cannon", WeaponKind::Weapon),
        "BP_GhostWeaponActor_C" => ("Ghost Plasma Cannons", WeaponKind::VehicleOrTurret),
        "BP_Magnum_WeaponActor_C" => ("Magnum", WeaponKind::Weapon),
        "BP_Needler_WeaponActor_C" => ("Needler", WeaponKind::Weapon),
        "BP_NeedleRifleWeaponActor_C" => ("Needle Rifle", WeaponKind::Weapon),
        "BP_PlasmaPistol_WeaponActor_C" => ("Plasma Pistol", WeaponKind::Weapon),
        "BP_PlasmaRifle_Red_WeaponActor_C" => ("Brute Plasma Rifle", WeaponKind::Weapon),
        "BP_PlasmaRifle_WeaponActor_C" => ("Plasma Rifle", WeaponKind::Weapon),
        "BP_RocketLauncher_WeaponActor_C" => ("Rocket Launcher", WeaponKind::Weapon),
        "BP_ScorpionAntiInfantryWeaponActor_C" => {
            ("Scorpion Machine Gun", WeaponKind::VehicleOrTurret)
        }
        "BP_ScorpionCannonWeaponActor_C" => ("Scorpion Cannon", WeaponKind::VehicleOrTurret),
        "BP_SentinelBeamWeaponActor_C" => ("Sentinel Beam", WeaponKind::Weapon),
        "BP_SeraphBomb_WeaponActor_C" => ("Seraph Bomb", WeaponKind::VehicleOrTurret),
        "BP_SeraphCannon_WeaponActor_C" => ("Seraph Cannon", WeaponKind::VehicleOrTurret),
        "BP_ShadeTurretWeaponActor_C" => ("Shade Turret", WeaponKind::VehicleOrTurret),
        "BP_Shotgun_WeaponActor_C" => ("Shotgun", WeaponKind::Weapon),
        "BP_SMG_WeaponActor_C" => ("SMG", WeaponKind::Weapon),
        "BP_SniperRifle_WeaponActor_C" => ("Sniper Rifle", WeaponKind::Weapon),
        "BP_SpaceBansheeDualCannonWeaponActor_C" => {
            ("Space Banshee Plasma Cannons", WeaponKind::VehicleOrTurret)
        }
        "BP_SpikeRifle_WeaponActor_C" => ("Spiker", WeaponKind::Weapon),
        "BP_Stanchion_WeaponActor_C" => ("Stanchion", WeaponKind::Weapon),
        "BP_TuningForkTurretWeaponActor_C" => ("Tuning Fork Turret", WeaponKind::VehicleOrTurret),
        "BP_Unarmed_WeaponActor_C" => ("Unarmed", WeaponKind::Weapon),
        "BP_WarthogChaingun_WeaponActor_C" => ("Warthog Chaingun", WeaponKind::VehicleOrTurret),
        "BP_WarthogHornWeaponActor_C" => ("Warthog", WeaponKind::VehicleOrTurret),
        "BP_WraithAntiInfantryWeaponActor_C" => {
            ("Wraith Plasma Cannons", WeaponKind::VehicleOrTurret)
        }
        "BP_WraithCannonWeaponActor_C" => ("Wraith Mortar", WeaponKind::VehicleOrTurret),
        _ => return None,
    };
    Some(result)
}

fn normalize(raw_id: &str) -> &str {
    let Some((prefix, suffix)) = raw_id.rsplit_once('_') else {
        return raw_id;
    };
    if suffix.chars().all(|character| character.is_ascii_digit()) {
        prefix
    } else {
        raw_id
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_transient_instance_suffix() {
        assert_eq!(
            lookup("BP_ShadeTurretWeaponActor_C_2147474917"),
            Some(("Shade Turret", WeaponKind::VehicleOrTurret))
        );
    }
}
