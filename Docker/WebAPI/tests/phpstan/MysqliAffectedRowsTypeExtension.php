<?php

declare(strict_types=1);

namespace VirtuSphere\PhpStan;

use mysqli;
use mysqli_stmt;
use PhpParser\Node\Expr;
use PhpParser\Node\Expr\PropertyFetch;
use PhpParser\Node\Identifier;
use PHPStan\Analyser\Scope;
use PHPStan\Type\ExpressionTypeResolverExtension;
use PHPStan\Type\IntegerRangeType;
use PHPStan\Type\ObjectType;
use PHPStan\Type\Type;
use PHPStan\Type\TypeCombinator;

/**
 * affected_rows as an integer. PHP declares int|string because a count above
 * PHP_INT_MAX would come back as a string; the product runs on 64-bit PHP
 * only, and no statement changes 2^63 rows.
 */
final class MysqliAffectedRowsTypeExtension implements ExpressionTypeResolverExtension
{
    public function getType(Expr $expr, Scope $scope): ?Type
    {
        if (!$expr instanceof PropertyFetch || !$expr->name instanceof Identifier || $expr->name->name !== 'affected_rows') {
            return null;
        }
        $owner = TypeCombinator::union(new ObjectType(mysqli::class), new ObjectType(mysqli_stmt::class));

        return $owner->isSuperTypeOf($scope->getType($expr->var))->yes() ? IntegerRangeType::fromInterval(-1, null) : null;
    }
}
