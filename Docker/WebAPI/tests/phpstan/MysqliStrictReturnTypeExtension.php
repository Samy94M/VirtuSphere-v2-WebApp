<?php

declare(strict_types=1);

namespace VirtuSphere\PhpStan;

use mysqli;
use mysqli_result;
use mysqli_stmt;
use PhpParser\Node\Expr;
use PhpParser\Node\Expr\BinaryOp\Concat;
use PhpParser\Node\Expr\MethodCall;
use PhpParser\Node\InterpolatedStringPart;
use PhpParser\Node\Scalar\InterpolatedString;
use PhpParser\Node\Scalar\String_;
use PHPStan\Analyser\Scope;
use PHPStan\Reflection\MethodReflection;
use PHPStan\Type\Constant\ConstantBooleanType;
use PHPStan\Type\DynamicMethodReturnTypeExtension;
use PHPStan\Type\ObjectType;
use PHPStan\Type\Type;
use PHPStan\Type\TypeCombinator;

/**
 * Return types of mysqli under MYSQLI_REPORT_ERROR | MYSQLI_REPORT_STRICT.
 *
 * lib/db.php sets that mode for every connection, so a failing prepare(),
 * query() or get_result() throws mysqli_sql_exception and never returns false.
 * PHPStan knows only the signature and reports every chained call.
 *
 * - prepare(): mysqli_stmt.
 * - query(): mysqli_result for a statement that yields a result set, true for
 *   one that does not, decided by the first keyword where the code shows it;
 *   mysqli_result|true where it does not.
 * - execute_query(): as query().
 * - get_result(): mysqli_result. Without a result set it returns false even in
 *   strict mode; the first access on that false is an Error, never a silent
 *   wrong value.
 * - fetch_assoc(): a row or null. False needs an unbuffered result, and the
 *   product never asks for one (MysqliStrictModeContractTest).
 */
final class MysqliStrictReturnTypeExtension implements DynamicMethodReturnTypeExtension
{
    /** @param class-string<mysqli>|class-string<mysqli_stmt>|class-string<mysqli_result> $className */
    public function __construct(private readonly string $className)
    {
    }

    public function getClass(): string
    {
        return $this->className;
    }

    public function isMethodSupported(MethodReflection $methodReflection): bool
    {
        $supported = match ($this->className) {
            mysqli::class => ['prepare', 'query', 'execute_query'],
            mysqli_stmt::class => ['get_result'],
            default => ['fetch_assoc'],
        };

        return in_array($methodReflection->getName(), $supported, true);
    }

    public function getTypeFromMethodCall(MethodReflection $methodReflection, MethodCall $methodCall, Scope $scope): ?Type
    {
        return match ($methodReflection->getName()) {
            'prepare' => new ObjectType(mysqli_stmt::class),
            'get_result' => new ObjectType(mysqli_result::class),
            'query', 'execute_query' => $this->queryType($methodCall, $scope),
            'fetch_assoc' => TypeCombinator::remove($methodReflection->getVariants()[0]->getReturnType(), new ConstantBooleanType(false)),
            default => null,
        };
    }

    private function queryType(MethodCall $call, Scope $scope): Type
    {
        $result = new ObjectType(mysqli_result::class);
        $args = $call->getArgs();
        $yields = [];
        foreach ($args === [] ? [] : $this->statementStarts($args[0]->value, $scope) as $start) {
            $yields[] = $this->yieldsResultSet($start);
        }
        if ($yields === [] || in_array(null, $yields, true) || (in_array(true, $yields, true) && in_array(false, $yields, true))) {
            return TypeCombinator::union($result, new ConstantBooleanType(true));
        }

        return $yields[0] ? $result : new ConstantBooleanType(true);
    }

    /** @return list<string> the text each possible statement begins with; empty when unknown */
    private function statementStarts(Expr $sql, Scope $scope): array
    {
        $constants = $scope->getType($sql)->getConstantStrings();
        if ($constants !== []) {
            return array_map(static fn ($type): string => $type->getValue(), $constants);
        }
        while ($sql instanceof Concat) {
            $sql = $sql->left;
        }
        if ($sql instanceof String_) {
            return [$sql->value];
        }
        if ($sql instanceof InterpolatedString && ($sql->parts[0] ?? null) instanceof InterpolatedStringPart) {
            return [$sql->parts[0]->value];
        }

        return [];
    }

    /** Null when the first keyword does not settle it, for example WITH or CALL. */
    private function yieldsResultSet(string $start): ?bool
    {
        if (preg_match('/^\s*([a-z]+)\b/i', $start, $matches) !== 1) {
            return null;
        }

        return match (strtoupper($matches[1])) {
            'SELECT', 'SHOW', 'DESCRIBE', 'EXPLAIN' => true,
            'INSERT', 'UPDATE', 'DELETE', 'REPLACE', 'ALTER', 'CREATE', 'DROP', 'SET' => false,
            default => null,
        };
    }
}
